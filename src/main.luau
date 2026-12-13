--!strict
-- Umbilical command line. Bundled with darklua and compiled with `lune build` into umbilical.exe
-- (scripts/exe.luau); `lune run src/main.luau <command>` runs it from source.

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")

local cliLib = require("./cli")
local dom = require("./lib/dom")
local locate = require("./lib/locate")
local mcpLib = require("./mcp")
local pathLib = require("./lib/path")
local platform = require("./lib/platform")
local projectLib = require("./lib/project")
local serveLib = require("./serve")
local snapshotLib = require("./lib/snapshot")
local sourcemapLib = require("./lib/sourcemap")
local testLib = require("./test")
local trayLib = require("./lib/tray")
local vfsLib = require("./lib/vfs")
local watcher = require("./lib/watcher")

local VERSION = "0.7.0"

local USAGE = [[
Umbilical: build, sync, test and MCP bridge between files, AI agents and Roblox Studio.

Usage: umbilical <command> [options]

Commands:
  build [PROJECT] -o <FILE>    Build a place (.rbxl, .rbxlx) or model (.rbxm, .rbxmx) from a project
      --plugin <NAME>          Write a model (.rbxm, .rbxmx) to Studio's local Plugins folder
      --watch                  Rebuild after every relevant file change (Ctrl+C to stop)
      --no-tray, --notify      With --watch: the status icon, as for serve
  locate [PROJECT]             Find sources offline (--instance A.B or --file PATH, optional --json)
  sourcemap [PROJECT]          Write the sourcemap luau-lsp reads (stdout, or -o <FILE>)
      --include-non-scripts    Keep instances that are neither scripts nor contain scripts
      --absolute               Absolute file paths
      --watch                  Rewrite -o <FILE> when the sourcemap changes (Ctrl+C to stop)
      --no-tray, --notify      With --watch: the status icon, as for serve
  serve [PROJECT]              Sync the project into Studio (the Umbilical plugin connects to it)
      --port <PORT>            Port on 127.0.0.1 (default: servePort, or 34873)
      --sourcemap <FILE>       Write sourcemap.json (with non-scripts) to <FILE> (default: <project>/sourcemap.json)
      --no-sourcemap           Do not write sourcemap.json
      --no-tray                No status icon (also UMBILICAL_NO_TRAY=1; there is none on CI)
      --notify                 Notify when the project breaks and when it builds again
  status [PROJECT]             Show sync status of a running `umbilical serve`
      --wait                   Wait until Studio acknowledges the latest revision
      --port <PORT>            Server port (default: UMBILICAL_PORT, servePort, or 34873)
      --timeout <SECONDS>      Wait timeout in seconds (default: 15)
      --json                   Print JSON
  logs [PROJECT]               Read or stream Output logs from the connected Studio
      --follow, -f             Stream new logs continuously (Ctrl+C to stop)
      --level <LEVELS>         Comma-separated filter: output,info,warning,error
      --contains <TEXT>        Case-insensitive substring filter
      --since <SEQ>            Only entries after this sequence number
      --limit <N>              Max entries (default: 200)
      --clear                  Clear the server log buffer
      --port <PORT>            Server port
      --json                   Print JSON (NDJSON with --follow)
  eval <CODE>                  Execute Luau in the connected Studio (Edit mode)
      --port <PORT>            Server port
      --timeout <SECONDS>      Execution timeout in seconds (default: 30)
      --json                   Print JSON
  stop [PROJECT]               Gracefully stop a running `umbilical serve`
      --port <PORT>            Server port
  doctor [PROJECT]             Diagnose Roblox Studio, plugin, icons, watcher, and server
      --port <PORT>            Server port
      --json                   Print JSON
  test [PROJECT]               Run Studio tests in the open Studio (via serve) or a hidden Studio
      --open                   Require the open Studio connected to `umbilical serve`
      --hidden                 Always launch a fresh hidden Studio (official RunScript CLI)
      --show                   Keep the launched Studio window visible (debugging)
      --script <FILE>          Luau test script to execute in Edit mode (repeatable)
      --eval <CODE>            Inline Luau code to execute in Edit mode (repeatable)
      --playtest <JSON>        Run StudioTestService:ExecutePlayModeAsync with JSON args (repeatable)
      --timeout <SECONDS>      Timeout per step in seconds (default: 150)
      --port <PORT>            Port of `umbilical serve` when using --open (default: servePort, or 34873)
      --json                   Print the full JSON report to stdout
  mcp [PROJECT]                Start the MCP server over stdio for AI agents
      --port <PORT>            Port of `umbilical serve` (default: UMBILICAL_PORT, servePort, or 34873)
  plugin install               Install the Umbilical Studio plugin and icon (Studio loads it on start)
  version                      Print the version

PROJECT is a *.project.json file or a folder with default.project.json (default: the current folder).
]]

type Args = {
	positional: { string },
	options: { [string]: string | boolean },
	multi: { [string]: { string } },
}

local VALUE_OPTIONS = {
	instance = true,
	file = true,
	output = true,
	plugin = true,
	port = true,
	sourcemap = true,
	script = true,
	eval = true,
	playtest = true,
	timeout = true,
	level = true,
	contains = true,
	since = true,
	limit = true,
}
local MULTI_OPTIONS = {
	script = true,
	eval = true,
	playtest = true,
}
local SHORT = { o = "output", f = "follow" }

local function fail(message: string): never
	stdio.ewrite(`error: {message}\n`)
	return process.exit(1)
end

local function parseArgs(raw: { string }, allowed: { [string]: boolean }): Args
	local args: Args = { positional = {}, options = {}, multi = {} }
	local i = 1
	while i <= #raw do
		local arg = raw[i]
		local long, inline = string.match(arg, "^%-%-([%w%-]+)=(.*)$")
		local name = long or string.match(arg, "^%-%-([%w%-]+)$")
		if not name then
			local short = string.match(arg, "^%-(%a)$")
			name = if short then SHORT[short] or short else nil
		end
		if name then
			if not allowed[name] then
				fail(`unknown option {arg}`)
			end
			if VALUE_OPTIONS[name] then
				local value = inline or raw[i + 1]
				if value == nil then
					fail(`{arg} needs a value`)
				end
				args.options[name] = value
				if MULTI_OPTIONS[name] then
					local list = args.multi[name]
					if not list then
						list = {}
						args.multi[name] = list
					end
					table.insert(list, value)
				end
				if not inline then
					i += 1
				end
			else
				args.options[name] = true
			end
		else
			table.insert(args.positional, arg)
		end
		i += 1
	end
	if #args.positional > 1 then
		fail(`unexpected argument {args.positional[2]}`)
	end
	return args
end

local function ensureParent(filePath: string)
	local parent = pathLib.parent(filePath)
	if parent ~= "." and not fs.isDir(parent) then
		fs.writeDir(parent)
	end
end

local function milliseconds(start: number): string
	return string.format("%.0f ms", (os.clock() - start) * 1000)
end

local function decodeHex(hex: string): string
	return (
		string.gsub(hex, "%x%x", function(byte: string): string
			return string.char(tonumber(byte, 16) :: number)
		end)
	)
end

-- --no-tray and --notify, which only the commands that keep running take.
local function trayFlags(args: Args, watching: boolean): (boolean, boolean)
	local noTray = args.options["no-tray"] == true
	local notify = args.options.notify == true
	if (noTray or notify) and not watching then
		fail(`{if notify then "--notify" else "--no-tray"} needs --watch`)
	end
	return noTray, notify
end

local function watchProject(
	projectPath: string,
	ignorePath: string?,
	command: string,
	noTray: boolean,
	notify: boolean,
	runOnce: () -> (snapshotLib.Snapshot, projectLib.Project)
)
	-- The status icon names the project, so read its file first: the first run may take a while, or fail.
	local okName, named = pcall(projectLib.load, projectPath, nil)
	local name: string = if okName then named.name else pathLib.fileName(projectPath)
	local folder: string = if okName then named.folder else pathLib.parent(projectPath)
	local session: watcher.Session? = nil
	local stopRequested = false
	local icon = trayLib.start({
		name = name,
		disabled = noTray,
		notify = notify,
		folder = function(): string
			return folder
		end,
		onStop = function()
			print("stopped from the status icon")
			stopRequested = true
			if session then
				session.stop()
			end
		end,
		log = function(line: string)
			print(line)
		end,
	})
	-- `broken` stays unknown while building, so that --notify speaks only of changes between ok and error.
	local function show(state: string, message: string?, broken: boolean?)
		icon.update({ state = state, project = name, command = command, error = message, broken = broken })
	end
	-- Runs once; the returned function shows the result on the status icon.
	local function attempt(): (boolean, any, any, () -> ())
		show("building")
		local ok, root, project = pcall(runOnce)
		if ok then
			name = project.name
			folder = project.folder
		else
			print("error: " .. tostring(root))
		end
		local function showResult()
			if ok then
				show("ok", nil, false)
			else
				show("error", tostring(root), true)
			end
		end
		return ok, root, project, showResult
	end

	local okInit, rootOrErr, projectOrNil, showInitial = attempt()
	local relevant: { [string]: boolean }
	local roots: { string }
	if okInit then
		relevant = watcher.relevantSet(rootOrErr, projectOrNil)
		roots = watcher.watchRoots(watcher.relevantPaths(rootOrErr, projectOrNil), projectOrNil.folder)
	else
		local okLoad, loaded = pcall(projectLib.load, projectPath, nil)
		if okLoad and type(loaded) == "table" then
			relevant = watcher.relevantSet(nil, loaded)
			roots = watcher.watchRoots(watcher.relevantPaths(nil, loaded), loaded.folder)
		else
			relevant = { [string.lower(projectPath)] = true }
			roots = { pathLib.parent(projectPath) }
		end
	end

	local ignorePaths: { [string]: boolean }? = if ignorePath
		then { [string.lower(ignorePath)] = true }
		else nil

	local watching = watcher.createSession({
		roots = roots,
		folders = if okInit then watcher.relevantFolders(rootOrErr) else nil,
		relevant = relevant,
		ignorePaths = ignorePaths,
		onStopped = function()
			print("error: the file watcher stopped")
			icon.stop()
			process.exit(1)
		end,
		onBatch = function(_since: number): { [string]: boolean }?
			local ok, root, project, showResult = attempt()
			showResult()
			if not ok then
				return nil
			end
			return watcher.relevantSet(root, project)
		end,
	})
	watching.start()
	session = watching
	-- Only now: a change made once the icon says "ok" or "error" is seen.
	showInitial()
	if stopRequested then
		watching.stop()
	else
		print("watching for changes (Ctrl+C to stop)")
		watching.run()
	end
	icon.stop()
end

local function build(raw: { string })
	local args =
		parseArgs(raw, { output = true, plugin = true, watch = true, ["no-tray"] = true, notify = true })
	local noTray, notify = trayFlags(args, args.options.watch == true)
	local output = args.options.output
	local pluginName = args.options.plugin
	if output ~= nil and pluginName ~= nil then
		fail("choose either -o/--output or --plugin, not both")
		return
	end
	if type(output) ~= "string" and type(pluginName) ~= "string" then
		fail(
			"build needs an output file or plugin name: umbilical build [PROJECT] (-o <FILE> | --plugin <NAME>)"
		)
		return
	end

	local kind: dom.OutputKind
	local outputPath: string
	if type(pluginName) == "string" then
		if pathLib.isAbsolute(pluginName) then
			fail("--plugin name cannot be absolute")
			return
		end
		local pluginKind = dom.outputKind(pluginName)
		if pluginKind ~= "rbxm" and pluginKind ~= "rbxmx" then
			fail(`{pluginName}: --plugin name must end in .rbxm or .rbxmx`)
			return
		end
		local pluginsFolder = cliLib.studioPluginsFolder()
		if not pluginsFolder then
			fail("could not find Roblox Studio's Plugins folder (is Roblox Studio installed?)")
			return
		end
		kind = pluginKind :: dom.OutputKind
		outputPath = pathLib.join(pluginsFolder, pluginName)
	else
		local detected = dom.outputKind(output :: string)
		if not detected then
			fail(`{output}: the output must end in .rbxl, .rbxlx, .rbxm or .rbxmx`)
			return
		end
		kind = detected :: dom.OutputKind
		outputPath = pathLib.absolute(output :: string)
	end

	local projectPath = projectLib.locate(args.positional[1])
	local function buildOnce(): (snapshotLib.Snapshot, projectLib.Project)
		local start = os.clock()
		local root, project = snapshotLib.fromProject(projectPath)
		local contents = dom.serialize(root, kind)
		ensureParent(outputPath)
		fs.writeFile(outputPath, contents)
		print(
			`built {pathLib.display(outputPath)}: {snapshotLib.count(root)} instances, {#contents} bytes, {milliseconds(
				start
			)}`
		)
		return root, project
	end

	if args.options.watch then
		watchProject(projectPath, outputPath, "build --watch", noTray, notify, buildOnce)
	else
		buildOnce()
	end
end

local function sourcemap(raw: { string })
	local args = parseArgs(raw, {
		output = true,
		["include-non-scripts"] = true,
		absolute = true,
		watch = true,
		["no-tray"] = true,
		notify = true,
	})
	local output = args.options.output
	local watch = args.options.watch == true
	local noTray, notify = trayFlags(args, watch)
	if watch and type(output) ~= "string" then
		fail("sourcemap --watch needs an output file: umbilical sourcemap [PROJECT] -o <FILE> --watch")
		return
	end
	local projectPath = projectLib.locate(args.positional[1])
	local includeNonScripts = args.options["include-non-scripts"] == true
	local absolute = args.options.absolute == true
	local outputPath: string? = if type(output) == "string" then pathLib.absolute(output) else nil
	local lastWritten: string? = if watch
			and outputPath
			and fs.isFile(outputPath)
		then fs.readFile(outputPath)
		else nil

	local function generateOnce(): (snapshotLib.Snapshot, projectLib.Project)
		local start = os.clock()
		local files = vfsLib.new()
		local root, project = snapshotLib.fromProject(projectPath, files, { sourcemapOnly = true })
		local encoded = sourcemapLib.encode(root, project.folder, {
			includeNonScripts = includeNonScripts,
			absolute = absolute,
		}, files)
		if outputPath then
			if not watch then
				ensureParent(outputPath)
				fs.writeFile(outputPath, encoded)
				print(`Created sourcemap at {output}`)
			elseif encoded ~= lastWritten then
				ensureParent(outputPath)
				fs.writeFile(outputPath, encoded)
				local firstWrite = lastWritten == nil
				lastWritten = encoded
				if firstWrite then
					print(`Created sourcemap at {output}`)
				else
					print(`updated {pathLib.display(outputPath)} ({milliseconds(start)})`)
				end
			end
		else
			print(encoded)
		end
		return root, project
	end

	if watch then
		watchProject(projectPath, outputPath, "sourcemap --watch", noTray, notify, generateOnce)
	else
		generateOnce()
	end
end

local function serveCommand(raw: { string })
	local args = parseArgs(
		raw,
		{ port = true, sourcemap = true, ["no-sourcemap"] = true, ["no-tray"] = true, notify = true }
	)
	if args.options.sourcemap ~= nil and args.options["no-sourcemap"] then
		fail("choose either --sourcemap or --no-sourcemap, not both")
		return
	end
	local port: number? = nil
	if args.options.port ~= nil then
		port = tonumber(args.options.port)
		if not port then
			fail(`--port needs a number`)
		end
	end
	local sourcemapPath: string? = if type(args.options.sourcemap) == "string"
		then pathLib.absolute(args.options.sourcemap)
		else nil
	serveLib.run(projectLib.locate(args.positional[1]), {
		port = port,
		version = VERSION,
		sourcemapPath = sourcemapPath,
		noSourcemap = args.options["no-sourcemap"] == true,
		noTray = args.options["no-tray"] == true,
		notify = args.options.notify == true,
	})
end

local function testCommand(raw: { string })
	local args = parseArgs(raw, {
		open = true,
		hidden = true,
		show = true,
		script = true,
		eval = true,
		playtest = true,
		timeout = true,
		port = true,
		json = true,
	})
	if args.options.open and args.options.hidden then
		fail("choose either --open or --hidden, not both")
	end
	local port: number? = nil
	if args.options.port ~= nil then
		port = tonumber(args.options.port)
		if not port then
			fail("--port needs a number")
		end
	end
	local timeout: number? = nil
	if args.options.timeout ~= nil then
		timeout = tonumber(args.options.timeout)
		if not timeout then
			fail("--timeout needs a number")
		end
	end
	local scripts: { testLib.ScriptItem } = {}
	for _, file in (args.multi.script or {}) :: { string } do
		local full = pathLib.absolute(file)
		if not fs.isFile(full) then
			fail(`script file not found: {file}`)
		end
		table.insert(scripts, { name = pathLib.fileName(full), code = fs.readFile(full) })
	end
	for i, code in (args.multi.eval or {}) :: { string } do
		table.insert(scripts, { name = `eval #{i}`, code = code })
	end
	local playtests: { testLib.PlaytestItem } = {}
	for i, rawJson in (args.multi.playtest or {}) :: { string } do
		local ok, parsed = pcall(serde.decode, "json" :: "json", rawJson)
		if not ok then
			fail(`--playtest #{i}: invalid JSON: {parsed}`)
		end
		local label = if type(parsed) == "table" and type(parsed.name) == "string"
			then parsed.name
			elseif type(parsed) == "table" and type(parsed.bench) == "string" then parsed.bench
			else `playtest #{i}`
		table.insert(playtests, { name = label, args = parsed })
	end
	local mode: testLib.Mode = if args.options.open
		then "open"
		elseif args.options.hidden or args.options.show then "hidden"
		else "auto"
	local projectPath: string? = nil
	if args.positional[1] then
		projectPath = projectLib.locate(args.positional[1])
	else
		local okLoc, located = pcall(projectLib.locate, nil)
		if okLoc then
			projectPath = located
		end
	end

	local report = testLib.execute({
		projectPath = projectPath,
		mode = mode,
		port = port,
		show = args.options.show == true,
		timeout = timeout,
		scripts = scripts,
		playtests = playtests,
	})

	if args.options.json then
		print(serde.encode("json", report, true))
	else
		local where = if report.mode == "open"
			then `open Studio (127.0.0.1:{report.port})`
			else "hidden Studio"
		print(`test ({where}):`)
		for _, step in report.steps do
			local mark = if step.ok then "ok  " else "FAIL"
			local dur = string.format("%.2f s", step.seconds)
			local detail = if not step.ok and step.error
				then ": " .. (string.gsub(step.error, "\n", "\n      "))
				elseif type(step.value) == "string" then ": " .. string.split(step.value, "\n")[1]
				else ""
			print(`{mark} [{step.kind}] {step.name} ({dur}){detail}`)
			if step.output then
				for _, line in step.output do
					print(`      [{line.level}] {line.message}`)
				end
			end
		end
		if report.studioSummary then
			print(report.studioSummary)
		end
		if report.error then
			print("error: " .. report.error)
		end
		print(string.format("%s (%.2f s)", if report.ok then "TEST OK" else "TEST FAILED", report.seconds))
	end
	process.exit(if report.ok then 0 else 1)
end

local function mcpCommand(raw: { string })
	local args = parseArgs(raw, { port = true })
	local port: number? = nil
	if args.options.port ~= nil then
		port = tonumber(args.options.port)
		if not port then
			fail("--port needs a number")
		end
	end
	local projectPath: string? = if args.positional[1] then projectLib.locate(args.positional[1]) else nil
	mcpLib.run({
		port = port,
		projectPath = projectPath,
		version = VERSION,
	})
end

local function pluginCommand(raw: { string })
	if raw[1] ~= "install" or #raw > 1 then
		fail("usage: umbilical plugin install")
		return
	end
	-- Generated by scripts/plugin.luau (lune run scripts/plugin.luau when running from source).
	local hex: string = require("./generated/plugin") :: any
	local model = decodeHex(hex)
	local folder = cliLib.studioPluginsFolder()
	if not folder then
		fail("could not find Roblox Studio's Plugins folder (is Roblox Studio installed?)")
		return
	end
	if not fs.isDir(folder) then
		fs.writeDir(folder)
	end
	local target = pathLib.join(folder, "Umbilical.rbxm")
	fs.writeFile(target, model)

	local icons: { dark: string, light: string } = require("./generated/icon") :: any
	local iconInstalled = 0
	if type(icons) == "table" and type(icons.dark) == "string" and #icons.dark > 0 then
		local darkBytes = decodeHex(icons.dark)
		local lightBytes = if type(icons.light) == "string" and #icons.light > 0
			then decodeHex(icons.light)
			else darkBytes
		for _, install in platform.studioInstalls() do
			local iconDir = pathLib.join(install.contentDir, "textures/Umbilical")
			if not fs.isDir(iconDir) then
				fs.writeDir(iconDir)
			end
			fs.writeFile(pathLib.join(iconDir, "icon-dark.png"), darkBytes)
			fs.writeFile(pathLib.join(iconDir, "icon-light.png"), lightBytes)
			fs.writeFile(pathLib.join(iconDir, "icon.png"), darkBytes)
			iconInstalled += 1
		end
	end

	print(
		`installed the Umbilical plugin ({VERSION}) in {target}{if iconInstalled > 0
			then ` and icon in {iconInstalled} Studio install(s)`
			else ""}; Studio loads it when it starts`
	)
end

local function statusCommand(raw: { string })
	local args = parseArgs(raw, { port = true, wait = true, timeout = true, json = true })
	local port: number? = if args.options.port ~= nil then tonumber(args.options.port) else nil
	if args.options.port ~= nil and not port then
		fail("--port needs a number")
	end
	local timeout: number? = if args.options.timeout ~= nil then tonumber(args.options.timeout) else nil
	if args.options.timeout ~= nil and not timeout then
		fail("--timeout needs a number")
	end
	cliLib.status({
		port = port,
		projectPath = args.positional[1],
		wait = args.options.wait == true,
		timeout = timeout,
		json = args.options.json == true,
	})
end

local function logsCommand(raw: { string })
	local args = parseArgs(raw, {
		port = true,
		follow = true,
		level = true,
		contains = true,
		since = true,
		limit = true,
		clear = true,
		json = true,
	})
	local port: number? = if args.options.port ~= nil then tonumber(args.options.port) else nil
	if args.options.port ~= nil and not port then
		fail("--port needs a number")
	end
	local since: number? = if args.options.since ~= nil then tonumber(args.options.since) else nil
	if args.options.since ~= nil and not since then
		fail("--since needs a number")
	end
	local limit: number? = if args.options.limit ~= nil then tonumber(args.options.limit) else nil
	if args.options.limit ~= nil and not limit then
		fail("--limit needs a number")
	end
	cliLib.logs({
		port = port,
		projectPath = args.positional[1],
		since = since,
		level = if type(args.options.level) == "string" then args.options.level else nil,
		contains = if type(args.options.contains) == "string" then args.options.contains else nil,
		limit = limit,
		follow = args.options.follow == true,
		clear = args.options.clear == true,
		json = args.options.json == true,
	})
end

local function evalCommand(raw: { string })
	local args = parseArgs(raw, { port = true, timeout = true, json = true })
	local code = args.positional[1]
	if not code then
		fail("eval needs Luau code: umbilical eval '<CODE>'")
		return
	end
	local port: number? = if args.options.port ~= nil then tonumber(args.options.port) else nil
	if args.options.port ~= nil and not port then
		fail("--port needs a number")
	end
	local timeout: number? = if args.options.timeout ~= nil then tonumber(args.options.timeout) else nil
	if args.options.timeout ~= nil and not timeout then
		fail("--timeout needs a number")
	end
	cliLib.eval({
		code = code,
		port = port,
		timeout = timeout,
		json = args.options.json == true,
	})
end

local function stopCommand(raw: { string })
	local args = parseArgs(raw, { port = true })
	local port: number? = if args.options.port ~= nil then tonumber(args.options.port) else nil
	if args.options.port ~= nil and not port then
		fail("--port needs a number")
	end
	cliLib.stop({ port = port, projectPath = args.positional[1] })
end

local function doctorCommand(raw: { string })
	local args = parseArgs(raw, { port = true, json = true })
	local port: number? = if args.options.port ~= nil then tonumber(args.options.port) else nil
	if args.options.port ~= nil and not port then
		fail("--port needs a number")
	end
	local hex: string = require("./generated/plugin") :: any
	cliLib.doctor({
		projectPath = args.positional[1],
		port = port,
		version = VERSION,
		expectedPluginBytes = decodeHex(hex),
		json = args.options.json == true,
	})
end

local COMMANDS: { [string]: (args: { string }) -> () } = {
	locate = function(raw)
		local args = parseArgs(raw, { instance = true, file = true, json = true })
		local result = locate.query(args.positional[1], args.options.instance, args.options.file)
		if args.options.json then
			print(locate.encode(result))
		elseif result.count == 0 then
			print("No matches")
		else
			for _, match in result.matches do
				local sources = if #match.filePaths > 0
					then table.concat(match.filePaths, ", ")
					else "(no direct file)"
				print(`{match.instance} ({match.className})  {sources}`)
			end
		end
	end,
	plugin = pluginCommand,
	build = build,
	sourcemap = sourcemap,
	serve = serveCommand,
	status = statusCommand,
	logs = logsCommand,
	eval = evalCommand,
	stop = stopCommand,
	doctor = doctorCommand,
	test = testCommand,
	mcp = mcpCommand,
	version = function()
		print(`umbilical {VERSION}`)
	end,
}

local command = process.args[1]
if command == nil or command == "help" or command == "--help" or command == "-h" then
	stdio.write(USAGE)
	process.exit(if command == nil then 1 else 0)
elseif command == "--version" or command == "-V" then
	command = "version"
end

local handler: ((args: { string }) -> ())? = COMMANDS[command :: string]
if not handler then
	fail(`unknown command {command}; see umbilical help`)
	return
end

local rest = table.move(process.args, 2, #process.args, 1, {})
local ok: boolean, err: any = pcall(handler :: (args: { string }) -> (), rest)
if not ok then
	-- Errors raised by Lune itself (a file system call, say) carry its stack trace: the message is what matters.
	local message = tostring(err)
	local trace = string.find(message, "\n[Stack Begin]", 1, true)
		or string.find(message, "\nstack traceback:", 1, true)
	fail(if trace then string.sub(message, 1, trace - 1) else message)
end
