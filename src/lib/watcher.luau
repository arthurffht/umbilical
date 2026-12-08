--!strict
-- Native file watching via `umbilical-native watch` (ReadDirectoryChangesW on Windows, FSEvents on macOS):
-- zero idle CPU and instant event delivery.

local fs = require("@lune/fs")
local process = require("@lune/process")
local task = require("@lune/task")

local native = require("./native")
local pathLib = require("./path")
local platform = require("./platform")
local projectLib = require("./project")
local snapshotLib = require("./snapshot")

type Snapshot = snapshotLib.Snapshot

local watcher = {}

local QUIET = 0.03
local MAX_DELAY = 0.3

export type Event = {
	kind: string,
	path: string,
}

export type Watcher = {
	-- Kills the watcher process.
	stop: () -> (),
}

-- Path to the native watcher helper (`umbilical-native`).
function watcher.executable(): string
	return native.executable()
end

-- A folder the project reaches through a symbolic link or junction (Rojo #278, #392).
export type Link = {
	-- The folder as the operating system reports it, every link resolved.
	canonical: string,
	-- The same folder as the project spells it.
	path: string,
}

-- Paths compare without case on Windows and macOS (their default file systems), exactly on Linux.
local function foldCase(value: string): string
	return if process.os == "linux" then value else string.lower(value)
end

-- The canonical path of each of `folders` that exists, keyed by `foldCase(folder)`, from `umbilical-native
-- realpath`. Empty when the helper cannot answer.
local function resolveFolders(folders: { string }): { [string]: string }
	local resolved: { [string]: string } = {}
	if #folders == 0 then
		return resolved
	end
	local lines = table.create(#folders)
	for i, folder in folders do
		lines[i] = platform.nativePath(folder)
	end
	-- Not `process.exec` with `stdio.stdin`: while other processes run, the child sometimes reads nothing.
	local ok, output = pcall(function(): string
		local child = process.create(watcher.executable(), { "realpath" })
		child.stdin:write(table.concat(lines, "\n") .. "\n")
		child.stdin:close()
		local text = child.stdout:readToEnd()
		if not child:status().ok then
			error("realpath failed", 0)
		end
		return text
	end)
	if not ok then
		return resolved
	end
	local answers = string.split(output, "\n")
	for i, folder in folders do
		local answer = string.gsub(answers[i] or "", "\r$", "")
		if answer ~= "" then
			resolved[foldCase(folder)] = pathLib.normalize(answer)
		end
	end
	return resolved
end

-- Which of `folders` (absolute) are links, or below a link that is not among them, with the folder each one shows.
function watcher.findLinks(folders: { string }): { Link }
	local unique: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, folder in folders do
		local key = foldCase(folder)
		if not seen[key] then
			seen[key] = true
			table.insert(unique, folder)
		end
	end
	local resolved = resolveFolders(unique)
	local links: { Link } = {}
	for _, folder in unique do
		local canonical = resolved[foldCase(folder)]
		if canonical then
			-- A folder below a link resolves to its parent's target plus its name: the parent's link covers it.
			local parentCanonical = resolved[foldCase(pathLib.parent(folder))]
			local expected = if parentCanonical
				then pathLib.joinChild(parentCanonical, pathLib.fileName(folder))
				else folder
			if foldCase(canonical) ~= foldCase(expected) then
				table.insert(links, { canonical = canonical, path = folder })
			end
		end
	end
	return links
end

-- The folders that hold the files of a snapshot (absolute, as the project spells them): `watcher.start` looks for
-- links among them.
function watcher.relevantFolders(root: Snapshot?): { string }
	local folders: { string } = {}
	local seen: { [string]: boolean } = {}
	local function visit(node: Snapshot)
		for _, filePath in node.relevantPaths do
			local folder = pathLib.parent(filePath)
			local key = foldCase(folder)
			if not seen[key] then
				seen[key] = true
				table.insert(folders, folder)
			end
		end
		for _, child in node.children do
			visit(child)
		end
	end
	if root then
		visit(root)
	end
	return folders
end

-- The watch roots plus the targets of `links` outside them (the helper does not follow links on Windows and
-- macOS), and the links whose events need translating.
local function linkedRoots(roots: { string }, folders: { string }): ({ string }, { Link })
	local all = table.clone(roots)
	table.move(folders, 1, #folders, #all + 1, all)
	local links = watcher.findLinks(all)
	if #links == 0 then
		return roots, links
	end
	local canonicalRoots: { string } = {}
	for _, root in roots do
		local canonical = root
		for _, link in links do
			if foldCase(link.path) == foldCase(root) then
				canonical = link.canonical
			end
		end
		table.insert(canonicalRoots, foldCase(canonical))
	end
	local out = table.clone(roots)
	for _, link in links do
		local target = foldCase(link.canonical)
		local covered = false
		for _, root in canonicalRoots do
			if pathLib.stripPrefix(target, root) ~= nil then
				covered = true
				break
			end
		end
		if not covered then
			table.insert(out, link.canonical)
			table.insert(canonicalRoots, target)
		end
	end
	return out, links
end

-- Watches `roots` (absolute folders) and calls `onEvent` for every change, from its own thread. Yields until the
-- watcher is ready. With `folders` (`watcher.relevantFolders`), a change in the target of a linked folder among
-- them is also reported under the path through the link; links made later are seen when the watcher restarts.
function watcher.start(roots: { string }, onEvent: (Event) -> (), folders: { string }?): Watcher
	local links: { Link } = {}
	if folders then
		roots, links = linkedRoots(roots, folders)
	end
	local foldedLinks: { { canonical: string, path: string } } = {}
	for _, link in links do
		table.insert(foldedLinks, { canonical = foldCase(link.canonical), path = link.path })
	end
	local function deliver(kind: string, full: string)
		onEvent({ kind = kind, path = full })
		if #foldedLinks > 0 then
			local folded = foldCase(full)
			for _, link in foldedLinks do
				local rest = pathLib.stripPrefix(folded, link.canonical)
				if rest then
					-- Folding keeps the length, so the tail keeps the case the helper reported.
					local tail = string.sub(full, #full - #rest + 1)
					onEvent({
						kind = kind,
						path = if rest == "" then link.path else pathLib.joinChild(link.path, tail),
					})
				end
			end
		end
	end

	local args: { string } = { "watch" }
	for _, root in roots do
		table.insert(args, platform.nativePath(root))
	end
	local child = process.create(watcher.executable(), args)
	local ready = false
	local stopped = false
	local pending = ""

	task.spawn(function()
		while true do
			local chunk = child.stdout:read()
			if chunk == nil or chunk == "" then
				break
			end
			pending ..= chunk
			while true do
				local newline = string.find(pending, "\n", 1, true)
				if not newline then
					break
				end
				local line = string.gsub(string.sub(pending, 1, newline - 1), "\r$", "")
				pending = string.sub(pending, newline + 1)
				if line == "ready" then
					ready = true
				else
					local kind, full = string.match(line, "^(%a+)|(.*)$")
					if kind == "ready" then
						ready = true
					elseif kind and full then
						deliver(kind, pathLib.normalize(full))
					end
				end
			end
		end
		if not stopped then
			ready = true
			onEvent({ kind = "Stopped", path = "" })
		end
	end)

	local started = os.clock()
	while not ready do
		if os.clock() - started > 10 then
			pcall(function()
				child.stdin:close()
			end)
			child:kill()
			error("the file watcher did not start within 10 s", 0)
		end
		task.wait(0.01)
	end
	return {
		stop = function()
			stopped = true
			pcall(function()
				child.stdin:close()
			end)
			child:kill()
		end,
	}
end

export type SessionOptions = {
	roots: { string },
	-- The folders of the project's files (`watcher.relevantFolders`), to follow linked folders among them.
	folders: { string }?,
	relevant: { [string]: boolean },
	ignorePaths: { [string]: boolean }?,
	initialDirty: boolean?,
	initialError: boolean?,
	onStopped: (() -> ())?,
	onBatch: (since: number) -> { [string]: boolean }?,
}

export type Session = {
	start: () -> (),
	stop: () -> (),
	isBusy: () -> boolean,
	run: () -> (),
}

-- The paths a snapshot and its project depend on, as the project spells them: the snapshot's files, the `$path`
-- targets (which may not exist yet: optional paths, or a folder about to be created) and the project file.
function watcher.relevantPaths(root: Snapshot?, project: projectLib.Project?): { string }
	local paths: { string } = {}
	if root then
		local function visit(node: Snapshot)
			table.move(node.relevantPaths, 1, #node.relevantPaths, #paths + 1, paths)
			for _, child in node.children do
				visit(child)
			end
		end
		visit(root)
	end
	if project then
		local function visitNode(node: projectLib.ProjectNode)
			if node.path then
				table.insert(paths, pathLib.join(project.folder, node.path.path))
			end
			for _, child in node.children do
				visitNode(child.node)
			end
		end
		visitNode(project.tree)
		table.insert(paths, project.filePath)
	end
	return paths
end

-- `watcher.relevantPaths` in lower case, for lookups.
function watcher.relevantSet(root: Snapshot?, project: projectLib.Project?): { [string]: boolean }
	local set: { [string]: boolean } = {}
	for _, filePath in watcher.relevantPaths(root, project) do
		set[string.lower(filePath)] = true
	end
	return set
end

local function existingAncestor(folder: string): string?
	local cur = folder
	while cur ~= "" and cur ~= "." do
		if fs.isDir(cur) then
			return cur
		end
		local parent = pathLib.parent(cur)
		if parent == cur then
			break
		end
		cur = parent
	end
	return nil
end

-- Folders to watch: the project folder, plus the folders (or nearest existing ancestors) of relevant paths outside it.
-- `paths` (`watcher.relevantPaths`) keep the project's spelling: in lower case, on Linux, the nearest existing
-- ancestor of `/home/Ana/Shared` would be `/home`.
function watcher.watchRoots(paths: { string }, projectFolder: string): { string }
	local roots: { string } = {}
	local projRoot = existingAncestor(projectFolder)
	if projRoot then
		table.insert(roots, projRoot)
	end
	local folderLower = string.lower(projectFolder)
	local external: { string } = {}
	local seenParents: { [string]: boolean } = {}
	for _, filePath in paths do
		local parent = pathLib.parent(filePath)
		if not seenParents[parent] and pathLib.stripPrefix(string.lower(filePath), folderLower) == nil then
			seenParents[parent] = true
			local folder = existingAncestor(parent)
			if folder and folder ~= "." then
				table.insert(external, folder)
			end
		end
	end
	table.sort(external)
	for _, folder in external do
		local folderLow = string.lower(folder)
		local covered = false
		for _, root in roots do
			if pathLib.stripPrefix(folderLow, string.lower(root)) ~= nil then
				covered = true
				break
			end
		end
		if not covered then
			for i = #roots, 1, -1 do
				if pathLib.stripPrefix(string.lower(roots[i]), folderLow) ~= nil then
					table.remove(roots, i)
				end
			end
			table.insert(roots, folder)
		end
	end
	return roots
end

-- Debounced project-watching loop shared by `serve`, `build --watch`, and `sourcemap --watch`.
-- Exits cleanly when `UMBILICAL_STOP_FILE` is set and that file is deleted (useful for tests behind Rokit shims).
function watcher.createSession(options: SessionOptions): Session
	local relevant = options.relevant
	local ignore = options.ignorePaths
	local inError = options.initialError == true
	local dirtySince: number? = nil
	local lastEvent = 0
	local busy = false
	local running = true
	local handle: Watcher? = nil
	local stopFile = process.env.UMBILICAL_STOP_FILE
	local watchStopFile = type(stopFile) == "string" and stopFile ~= ""

	local function onEvent(event: Event)
		if event.kind == "Stopped" then
			if options.onStopped then
				options.onStopped()
			else
				print("error: the file watcher stopped")
				process.exit(1)
			end
			return
		end
		local lower = string.lower(event.path)
		if ignore and ignore[lower] then
			return
		end
		if
			inError
			or event.kind == "Overflow"
			or relevant[lower]
			or relevant[pathLib.parent(lower)]
			or projectLib.isProjectFile(lower)
		then
			lastEvent = os.clock()
			if not dirtySince then
				dirtySince = lastEvent
			end
		end
	end

	local function stop()
		running = false
		if handle then
			handle.stop()
			handle = nil
		end
	end

	return {
		start = function()
			handle = watcher.start(options.roots, onEvent, options.folders)
			if options.initialDirty then
				local now = os.clock()
				dirtySince = now
				lastEvent = now
			end
		end,
		stop = stop,
		isBusy = function(): boolean
			return dirtySince ~= nil or busy
		end,
		run = function()
			while running do
				task.wait(0.01)
				if watchStopFile and not fs.isFile(stopFile :: string) then
					stop()
					break
				end
				local since = dirtySince
				if since then
					local now = os.clock()
					if now - lastEvent >= QUIET or now - since >= MAX_DELAY then
						dirtySince = nil
						busy = true
						local updated = options.onBatch(since)
						if updated then
							relevant = updated
							inError = false
						else
							inError = true
						end
						busy = false
					end
				end
			end
		end,
	}
end

return watcher
