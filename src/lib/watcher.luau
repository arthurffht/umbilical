--!strict
-- Native file watching via `umbilical-native watch` (ReadDirectoryChangesW on Windows, FSEvents on macOS):
-- zero idle CPU and instant event delivery.

local fs = require("@lune/fs")
local process = require("@lune/process")
local task = require("@lune/task")

local native = require("./native")
local pathLib = require("./path")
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

-- Watches `roots` (absolute folders) and calls `onEvent` for every change, from its own thread. Yields until the
-- watcher is ready.
function watcher.start(roots: { string }, onEvent: (Event) -> ()): Watcher
	local args: { string } = { "watch" }
	for _, root in roots do
		local arg = if process.os == "windows" then (string.gsub(root, "/", "\\")) else root
		table.insert(args, arg)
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
						onEvent({ kind = kind, path = pathLib.normalize(full) })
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

function watcher.relevantSet(root: Snapshot?, project: projectLib.Project?): { [string]: boolean }
	local set: { [string]: boolean } = {}
	if root then
		local function visit(node: Snapshot)
			for _, filePath in node.relevantPaths do
				set[string.lower(filePath)] = true
			end
			for _, child in node.children do
				visit(child)
			end
		end
		visit(root)
	end
	if project then
		-- $path targets that do not exist yet (optional paths, or a folder about to be created).
		local function visitNode(node: projectLib.ProjectNode)
			if node.path then
				set[string.lower(pathLib.join(project.folder, node.path.path))] = true
			end
			for _, child in node.children do
				visitNode(child.node)
			end
		end
		visitNode(project.tree)
		set[string.lower(project.filePath)] = true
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
function watcher.watchRoots(set: { [string]: boolean }, projectFolder: string): { string }
	local roots: { string } = {}
	local projRoot = existingAncestor(projectFolder)
	if projRoot then
		table.insert(roots, projRoot)
	end
	local folderLower = string.lower(projectFolder)
	local external: { string } = {}
	for filePath in set do
		if pathLib.stripPrefix(filePath, folderLower) == nil then
			local folder = existingAncestor(pathLib.parent(filePath))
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
			handle = watcher.start(options.roots, onEvent)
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
