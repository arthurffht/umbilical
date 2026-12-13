--!strict
-- The status icon (docs/engineering/phase5.md, item 8): runs `umbilical-native tray <name>` while `serve` or a `--watch` command
-- runs, sends it a line on every state change and acts on the menu choices it prints back. Everything here is best
-- effort: a missing, failing, crashing or hanging helper never affects the command.
--
-- Environment:
--   UMBILICAL_NO_TRAY=1          no status icon (like --no-tray)
--   CI                           no status icon on CI
--   UMBILICAL_TRAY_HELPER=<exe>  the program to run instead of the embedded helper
--   UMBILICAL_TRAY_TEST=<dir>    for tests: runs the helper with --test, even on CI, records every line sent to it
--                                (`> ...`) and read from it (`< ...`) in <dir>/tray.log, and passes it the lines of
--                                <dir>/clicks, which it then deletes

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local native = require("./native")
local pathLib = require("./path")
local platform = require("./platform")

local tray = {}

-- How long `stop` waits for the helper to remove its icon and exit before killing it.
local STOP_TIMEOUT = 3
-- Longer error messages are cut here; the tooltip shows less still.
local ERROR_LIMIT = 1000

export type State = {
	-- serve: waiting, syncing, synced, error. --watch commands: building, ok, error.
	state: string,
	project: string,
	-- Set by the --watch commands.
	command: string?,
	port: number?,
	clients: number?,
	revision: number?,
	error: string?,
	-- The project does not build (an apply error in Studio does not count): drives the --notify notifications. Nil
	-- while that is not known yet (building).
	broken: boolean?,
}

export type Options = {
	name: string,
	-- --no-tray
	disabled: boolean?,
	-- --notify
	notify: boolean?,
	-- The project folder, for the menu's "Open project folder" and "Open in editor".
	folder: () -> string,
	-- The menu's "Stop server".
	onStop: () -> (),
	log: (string) -> (),
}

export type Tray = {
	update: (State) -> (),
	-- Removes the icon: closes the helper's input and waits for it to exit. Safe to call more than once.
	stop: () -> (),
}

export type Mode = "off" | "on" | "test"

local function isSet(value: string?): boolean
	return value ~= nil and value ~= "" and value ~= "0" and string.lower(value) ~= "false"
end

function tray.mode(disabled: boolean?, env: { [string]: string }): Mode
	if disabled or isSet(env.UMBILICAL_NO_TRAY) then
		return "off"
	end
	if env.UMBILICAL_TRAY_TEST and env.UMBILICAL_TRAY_TEST ~= "" then
		return "test"
	end
	if isSet(env.CI) then
		return "off"
	end
	return "on"
end

local function clean(text: string?): string?
	if text == nil then
		return nil
	end
	local cut = string.sub(text, 1, ERROR_LIMIT)
	-- Cut at a character boundary; the JSON encoder refuses invalid UTF-8.
	for _ = 1, 4 do
		if utf8.len(cut) then
			return cut
		end
		cut = string.sub(cut, 1, #cut - 1)
	end
	return "the message is not valid UTF-8"
end

-- The line for a state; `notify` asks the helper to show a notification.
function tray.encode(state: State, notify: ("broken" | "fixed")?): string
	local message: { [string]: any } = {
		state = state.state,
		project = clean(state.project) or "",
		command = state.command,
		port = state.port,
		clients = state.clients,
		revision = state.revision,
		error = clean(state.error),
		notify = notify,
	}
	return serde.encode("json", message)
end

local function signature(state: State): string
	return table.concat({
		state.state,
		state.project,
		state.command or "",
		tostring(state.port),
		tostring(state.clients),
		tostring(state.revision),
		state.error or "",
	}, "\0")
end

local function firstLine(value: any): string
	return string.match(tostring(value), "[^\r\n]+") or "unknown error"
end

local function disabledTray(): Tray
	return {
		update = function(_state: State) end,
		stop = function() end,
	}
end

local function openFolder(folder: string, log: (string) -> ())
	local manager = process.env.UMBILICAL_FILE_MANAGER
	local program: string = if manager and manager ~= ""
		then manager
		elseif platform.isWindows() then "explorer.exe"
		elseif platform.isMacOS() then "/usr/bin/open"
		else "xdg-open"
	local ok, err = pcall(function()
		local child = process.create(program, { platform.nativePath(folder) })
		-- explorer.exe exits with 1 even when it opens the folder.
		child.stdout:readToEnd()
	end)
	if not ok then
		log(`warning: could not open {pathLib.display(folder)}: {firstLine(err)}`)
	end
end

local function openEditor(folder: string, log: (string) -> ())
	local ok, result = pcall(function()
		return process.exec(native.executable(), { "open", platform.nativePath(folder) })
	end)
	if not ok then
		log(`warning: could not open the editor: {firstLine(result)}`)
	elseif not result.ok then
		log(`warning: could not open the editor: {firstLine(result.stderr)}`)
	end
end

-- Starts the status icon, or returns one that does nothing when it is turned off or cannot start.
function tray.start(options: Options): Tray
	local mode = tray.mode(options.disabled, process.env)
	if mode == "off" then
		return disabledTray()
	end
	local testDir: string? = if mode == "test" then pathLib.absolute(process.env.UMBILICAL_TRAY_TEST) else nil
	local record: { string } = {}
	local function note(line: string)
		if testDir then
			table.insert(record, line)
			pcall(function()
				if not fs.isDir(testDir) then
					fs.writeDir(testDir)
				end
				fs.writeFile(pathLib.join(testDir, "tray.log"), table.concat(record, "\n") .. "\n")
			end)
		end
	end

	local started, childOrError = pcall(function()
		local override = process.env.UMBILICAL_TRAY_HELPER
		local helper: string = if override and override ~= "" then override else native.executable()
		local args = { "tray", options.name }
		if testDir then
			table.insert(args, "--test")
		end
		return process.create(helper, args)
	end)
	if not started then
		options.log(`no status icon: {firstLine(childOrError)}`)
		return disabledTray()
	end
	local child = childOrError :: process.ChildProcess

	local stopping = false
	local exited = false
	local unavailable = false
	-- The helper no longer takes lines.
	local closed = false

	type Pending = { line: string, keep: boolean }
	local queue: { Pending } = {}
	local writing = false

	-- Writes run on their own thread: a helper that stops reading delays nothing else.
	local function flush()
		if writing or closed then
			return
		end
		writing = true
		task.spawn(function()
			while #queue > 0 and not closed do
				local item = table.remove(queue, 1) :: Pending
				if not pcall(function()
					child.stdin:write(item.line .. "\n")
				end) then
					closed = true
				end
			end
			writing = false
		end)
	end

	local function send(line: string, keep: boolean)
		if closed or stopping then
			return
		end
		note("> " .. line)
		-- Only the latest state matters: a line still waiting is replaced, unless it carries a notification.
		local last = queue[#queue]
		if last and not last.keep then
			queue[#queue] = nil
		end
		table.insert(queue, { line = line, keep = keep })
		flush()
	end

	local function received(line: string)
		note("< " .. line)
		local reason = string.match(line, "^unavailable|(.*)$")
		if reason then
			unavailable = true
			closed = true
			options.log(`no status icon: {reason}`)
		elseif stopping then
			return
		elseif line == "stop" then
			task.spawn(options.onStop)
		elseif line == "open-folder" then
			task.spawn(openFolder, options.folder(), options.log)
		elseif line == "open-editor" then
			task.spawn(openEditor, options.folder(), options.log)
		end
		-- "ready" needs nothing, and the helper has already done "copy-port".
	end

	local lastStderr = ""
	task.spawn(function()
		pcall(function()
			while true do
				local chunk = child.stderr:read()
				if chunk == nil or chunk == "" then
					break
				end
				lastStderr = string.match(chunk, "([^\r\n]+)[\r\n]*$") or lastStderr
			end
		end)
	end)

	local outputDone = false
	task.spawn(function()
		pcall(function()
			local pending = ""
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
					received(line)
				end
			end
		end)
		outputDone = true
	end)

	task.spawn(function()
		local ok, result = pcall(function()
			return child:status()
		end)
		exited = true
		closed = true
		-- Let the last lines arrive: an `unavailable` helper exits right after saying why.
		local waited = os.clock()
		while not outputDone and os.clock() - waited < 1 do
			task.wait(0.01)
		end
		if not stopping and not unavailable then
			local code = if ok then tostring(result.code) else "?"
			local detail = if lastStderr ~= "" then `: {lastStderr}` else ""
			options.log(`the status icon stopped (exit code {code}{detail}); everything else keeps running`)
		end
	end)

	if testDir then
		local clicks = pathLib.join(testDir, "clicks")
		task.spawn(function()
			while not stopping and not exited do
				if fs.isFile(clicks) then
					local ok, text = pcall(fs.readFile, clicks)
					if ok and string.sub(text, -1) == "\n" then
						fs.removeFile(clicks)
						for line in string.gmatch(text, "[^\r\n]+") do
							send(line, true)
						end
					end
				end
				task.wait(0.02)
			end
		end)
	end

	local lastSignature = ""
	local wasBroken = false

	return {
		update = function(state: State)
			local notify: ("broken" | "fixed")? = nil
			if options.notify and state.broken ~= nil then
				local broken = state.broken == true
				if broken ~= wasBroken then
					notify = if broken then "broken" else "fixed"
				end
				wasBroken = broken
			end
			local current = signature(state)
			if current == lastSignature and notify == nil then
				return
			end
			lastSignature = current
			local ok, line = pcall(tray.encode, state, notify)
			if ok then
				send(line, notify ~= nil)
			end
		end,
		stop = function()
			if not stopping then
				stopping = true
				-- Closing stdin asks the helper to remove its icon and exit.
				task.spawn(function()
					pcall(function()
						child.stdin:close()
					end)
				end)
			end
			local waited = os.clock()
			while not exited and os.clock() - waited < STOP_TIMEOUT do
				task.wait(0.01)
			end
			if not exited then
				pcall(function()
					child:kill()
				end)
			end
		end,
	}
end

return tray
