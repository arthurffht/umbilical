--!strict
-- End-to-end tests for `build --watch`, `build --plugin`, `build --plugin --watch`, and `sourcemap --watch`.
-- Uses `UMBILICAL_STOP_FILE` so watched processes exit cleanly even behind a Rokit shim or compiled exe.
--
--   lune run tests/watch.luau [--exe <umbilical.exe>]

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local cli = require("../src/cli")
local pathLib = require("../src/lib/path")
local trayLog = require("./lib/tray_log")

local exeIndex = table.find(process.args, "--exe")
local EXE = if exeIndex then process.args[exeIndex + 1] else nil
local WORK = pathLib.absolute("build/watch-test")

local failures = 0
local function check(name: string, ok: boolean, detail: string?)
	print(`{if ok then "ok  " else "FAIL"} {name}{if detail and not ok then ": " .. detail else ""}`)
	if not ok then
		failures += 1
	end
end

if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
fs.writeDir(WORK)

-- Variables for every command the test starts: Lune's process.exec does not pass on what the test sets in
-- process.env after it started.
local extraEnv: { [string]: string } = {}

local function runCli(args: { string }): process.ExecResult
	if EXE then
		return process.exec(EXE, args, { env = extraEnv })
	end
	local full = { "run", "src/main.luau" }
	table.move(args, 1, #args, 3, full)
	return process.exec("lune", full, { env = extraEnv })
end

type WatchedProc = {
	child: process.ChildProcess,
	stopFile: string,
	lines: { string },
	stop: () -> boolean,
}

local function spawnWatched(args: { string }, stopName: string, extra: { [string]: string }?): WatchedProc
	local stopFile = pathLib.join(WORK, stopName)
	fs.writeFile(stopFile, "run\n")
	local env: { [string]: string } = {}
	for k, v in process.env do
		if type(v) == "string" then
			env[k] = v
		end
	end
	env.UMBILICAL_STOP_FILE = stopFile
	-- No status icon while testing; section 5 drives it in its test mode.
	env.UMBILICAL_NO_TRAY = "1"
	if extra then
		for name, value in extra do
			env[name] = value
		end
	end

	local child = if EXE
		then process.create(EXE, args, { env = env })
		else process.create("lune", { "run", "src/main.luau", table.unpack(args) }, { env = env })

	local lines: { string } = {}
	local buf = ""
	task.spawn(function()
		while true do
			local chunk = child.stdout:read()
			if chunk == nil or chunk == "" then
				break
			end
			buf ..= chunk
			while true do
				local nl = string.find(buf, "\n", 1, true)
				if not nl then
					break
				end
				local line = string.gsub(string.sub(buf, 1, nl - 1), "\r$", "")
				buf = string.sub(buf, nl + 1)
				if line ~= "" then
					table.insert(lines, line)
				end
			end
		end
	end)

	return {
		child = child,
		stopFile = stopFile,
		lines = lines,
		stop = function(): boolean
			if fs.isFile(stopFile) then
				fs.removeFile(stopFile)
			end
			local exited: { ok: boolean, code: number }? = nil
			task.spawn(function()
				exited = child:status()
			end)
			local waitStarted = os.clock()
			while exited == nil and os.clock() - waitStarted < 20 do
				task.wait(0.05)
			end
			local status = exited
			if status == nil then
				local tail = table.move(lines, math.max(1, #lines - 5), #lines, 1, {})
				print(
					`  still running 20 s after its stop file was deleted; last output: {table.concat(
						tail,
						" | "
					)}`
				)
				child:kill()
				return false
			end
			if not status.ok then
				-- Diagnostics for a rare failure seen once on the Windows CI runner.
				local tail = table.move(lines, math.max(1, #lines - 5), #lines, 1, {})
				print(`  exit code {status.code}; last output: {table.concat(tail, " | ")}`)
			end
			return status.ok
		end,
	}
end

local function waitUntil(timeoutSeconds: number, predicate: () -> boolean): boolean
	local started = os.clock()
	while os.clock() - started < timeoutSeconds do
		if predicate() then
			return true
		end
		task.wait(0.02)
	end
	return false
end

local function findScriptSource(root: roblox.Instance, names: { string }): string?
	local cur: roblox.Instance? = root
	for _, name in names do
		if not cur then
			return nil
		end
		cur = cur:FindFirstChild(name)
	end
	return if cur then (cur :: any).Source else nil
end

local function isWatching(lines: { string }): boolean
	for _, line in lines do
		if string.find(line, "watching for changes", 1, true) then
			return true
		end
	end
	return false
end

-- 1. `umbilical build -o FILE --watch`
do
	local projDir = WORK .. "/build-proj"
	local projFile = projDir .. "/default.project.json"
	local outFile = WORK .. "/out/Dev.rbxl"
	fs.copy("tests/fixtures/full", projDir)

	local proc = spawnWatched({ "build", projFile, "-o", outFile, "--watch" }, "stop-build")
	local built1 = waitUntil(10, function()
		return fs.isFile(outFile) and isWatching(proc.lines)
	end)
	local initialBytes = if built1 then fs.readFile(outFile) else ""
	local initialOk = false
	if built1 then
		local place = roblox.deserializePlace(initialBytes)
		local src = findScriptSource(place, { "ReplicatedStorage", "Shared", "Util" })
		initialOk = type(src) == "string" and string.find(src, "Util", 1, true) ~= nil
	end
	check("build --watch creates initial place file", built1 and initialOk)

	local linesBefore2 = #proc.lines
	fs.writeFile(projDir .. "/src/shared/Util.luau", 'return "watch-build-v2"\n')
	local built2 = waitUntil(10, function()
		return fs.isFile(outFile) and fs.readFile(outFile) ~= initialBytes and #proc.lines > linesBefore2
	end)
	local updatedOk = false
	if built2 then
		local place = roblox.deserializePlace(fs.readFile(outFile))
		local src = findScriptSource(place, { "ReplicatedStorage", "Shared", "Util" })
		updatedOk = src == 'return "watch-build-v2"\n'
	end
	check("build --watch rebuilds when a script changes", built2 and updatedOk)

	-- Break project file: prints error and keeps watching, then recovers on fix.
	local goodProj = fs.readFile(projFile)
	local linesBeforeErr = #proc.lines
	fs.writeFile(projFile, "{ broken")
	local sawError = waitUntil(10, function()
		for i = linesBeforeErr + 1, #proc.lines do
			if string.find(proc.lines[i], "error:", 1, true) then
				return true
			end
		end
		return false
	end)
	check("build --watch prints error on invalid project and keeps watching", sawError)

	local bytesBeforeFix = fs.readFile(outFile)
	fs.writeFile(projDir .. "/src/shared/Util.luau", 'return "watch-build-v3"\n')
	fs.writeFile(projFile, goodProj)
	local built3 = waitUntil(10, function()
		return fs.readFile(outFile) ~= bytesBeforeFix
	end)
	local recoveredOk = false
	if built3 then
		local place = roblox.deserializePlace(fs.readFile(outFile))
		local src = findScriptSource(place, { "ReplicatedStorage", "Shared", "Util" })
		recoveredOk = src == 'return "watch-build-v3"\n'
	end
	check("build --watch recovers after project error is fixed", built3 and recoveredOk)

	-- #7: Fix inside a new nested folder while in error state is picked up.
	local linesBeforeNewFixErr = #proc.lines
	fs.writeFile(
		projFile,
		(
			string.gsub(
				goodProj,
				'"Shared":',
				'"NewFix": { "$className": "Folder", "Sub": { "$path": "src/newfix/sub" } }, "Shared":'
			)
		)
	)
	local sawNewFixErr = waitUntil(10, function()
		for i = linesBeforeNewFixErr + 1, #proc.lines do
			if string.find(proc.lines[i], "error:", 1, true) then
				return true
			end
		end
		return false
	end)
	check("build --watch enters error state on missing new folder", sawNewFixErr)
	local bytesBeforeNewFix = fs.readFile(outFile)
	fs.writeDir(projDir .. "/src/newfix/sub")
	fs.writeFile(projDir .. "/src/newfix/sub/Fixed.luau", 'return "fixed-in-new-folder"\n')
	local builtNewFix = waitUntil(10, function()
		return fs.readFile(outFile) ~= bytesBeforeNewFix
	end)
	local newFixOk = false
	if builtNewFix then
		local place = roblox.deserializePlace(fs.readFile(outFile))
		local src = findScriptSource(place, { "ReplicatedStorage", "NewFix", "Sub", "Fixed" })
		newFixOk = src == 'return "fixed-in-new-folder"\n'
	end
	check("build --watch detects fix inside a new folder while in error state", builtNewFix and newFixOk)

	check("build --watch exits cleanly when stop file is removed", proc.stop())
end

-- 2. `umbilical build --plugin NAME` and `--plugin NAME --watch`
do
	-- A machine without Studio (a Linux CI runner) has no plugins folder: point Umbilical at one for the test.
	if cli.studioPluginsFolder() == nil then
		process.env.UMBILICAL_STUDIO_PLUGINS = WORK .. "/studio-plugins"
		extraEnv.UMBILICAL_STUDIO_PLUGINS = WORK .. "/studio-plugins"
		fs.writeDir(WORK .. "/studio-plugins")
	end
	local pluginsFolder = cli.studioPluginsFolder()
	assert(pluginsFolder ~= nil, "Studio Plugins folder is required for --plugin test")
	local pluginName = `__UmbilicalWatchTest_{os.time()}_{math.floor((os.clock() % 1000) * 1000)}.rbxm`
	local pluginTarget = pathLib.join(pluginsFolder :: string, pluginName)
	local projDir = WORK .. "/plugin-proj"
	local projFile = projDir .. "/model.project.json"
	fs.copy("tests/fixtures/full", projDir)

	local oneShot = runCli({ "build", projFile, "--plugin", pluginName })
	local oneShotOk = oneShot.ok and fs.isFile(pluginTarget)
	if oneShotOk then
		local models = roblox.deserializeModel(fs.readFile(pluginTarget))
		oneShotOk = #models == 1 and models[1].Name == "FixtureModel"
	end
	check("build --plugin writes model to Studio Plugins folder", oneShotOk, oneShot.stdout .. oneShot.stderr)
	if fs.isFile(pluginTarget) then
		fs.removeFile(pluginTarget)
	end

	local proc = spawnWatched({ "build", projFile, "--plugin", pluginName, "--watch" }, "stop-plugin")
	local built1 = waitUntil(10, function()
		return fs.isFile(pluginTarget) and isWatching(proc.lines)
	end)
	local initialBytes = if built1 then fs.readFile(pluginTarget) else ""
	fs.writeFile(projDir .. "/src/shared/Util.luau", 'return "plugin-watch-v2"\n')
	local built2 = waitUntil(10, function()
		return fs.isFile(pluginTarget) and fs.readFile(pluginTarget) ~= initialBytes
	end)
	local modelOk = false
	if built2 then
		local models = roblox.deserializeModel(fs.readFile(pluginTarget))
		local src = if #models == 1 then findScriptSource(models[1], { "Shared", "Util" }) else nil
		modelOk = src == 'return "plugin-watch-v2"\n'
	end
	check("build --plugin --watch rebuilds plugin model on change", built1 and built2 and modelOk)
	check("build --plugin --watch exits cleanly", proc.stop())
	if fs.isFile(pluginTarget) then
		fs.removeFile(pluginTarget)
	end
end

-- 3. `umbilical sourcemap -o FILE --include-non-scripts --absolute --watch`
do
	local projDir = WORK .. "/sm-proj"
	local projFile = projDir .. "/default.project.json"
	local outFile = WORK .. "/out/sourcemap.json"
	fs.copy("tests/fixtures/full", projDir)

	local proc = spawnWatched(
		{ "sourcemap", projFile, "-o", outFile, "--include-non-scripts", "--absolute", "--watch" },
		"stop-sm"
	)
	local created = waitUntil(10, function()
		return fs.isFile(outFile) and isWatching(proc.lines)
	end)
	local sm1 = if created then fs.readFile(outFile) else ""
	local okDec1, decoded1 = pcall(serde.decode, "json" :: "json", sm1)
	local hasAbs = string.find(sm1, projDir, 1, true) ~= nil
	local hasNonScripts = string.find(sm1, '"Workspace"', 1, true) ~= nil
	check(
		"sourcemap --watch creates initial sourcemap with --include-non-scripts and --absolute",
		created and okDec1 and type(decoded1) == "table" and hasAbs and hasNonScripts
	)

	-- Code-only edit: sourcemap content does not change, so it should not rewrite.
	local linesAfterInit = #proc.lines
	fs.writeFile(projDir .. "/src/shared/Util.luau", 'return "same-structure"\n')
	task.wait(0.5)
	check("sourcemap --watch skips rewrite when content is unchanged", #proc.lines == linesAfterInit)

	-- Structural change: add a script -> sourcemap rewrites.
	fs.writeFile(projDir .. "/src/shared/WatchAdded.luau", "return true\n")
	local updated = waitUntil(10, function()
		return fs.isFile(outFile) and fs.readFile(outFile) ~= sm1 and #proc.lines > linesAfterInit
	end)
	local sm2 = if updated then fs.readFile(outFile) else ""
	local okDec2 = pcall(serde.decode, "json" :: "json", sm2)
	check(
		"sourcemap --watch rewrites file when structure changes",
		updated and okDec2 and string.find(sm2, '"WatchAdded"', 1, true) ~= nil
	)

	-- #7: Fix inside a new nested folder while sourcemap --watch is in error state.
	local linesBeforeSmErr = #proc.lines
	local goodSmProj = fs.readFile(projFile)
	fs.writeFile(
		projFile,
		(
			string.gsub(
				goodSmProj,
				'"Shared":',
				'"NewSmFix": { "$className": "Folder", "Sub": { "$path": "src/newsmfix/sub" } }, "Shared":'
			)
		)
	)
	local sawSmErr = waitUntil(10, function()
		for i = linesBeforeSmErr + 1, #proc.lines do
			if string.find(proc.lines[i], "error:", 1, true) then
				return true
			end
		end
		return false
	end)
	check("sourcemap --watch enters error state on missing folder", sawSmErr)
	fs.writeDir(projDir .. "/src/newsmfix/sub")
	fs.writeFile(projDir .. "/src/newsmfix/sub/FixedSm.luau", "return true\n")
	local updatedSmFix = waitUntil(10, function()
		return fs.readFile(outFile) ~= sm2 and string.find(fs.readFile(outFile), '"FixedSm"', 1, true) ~= nil
	end)
	check("sourcemap --watch detects fix inside a new folder while in error state", updatedSmFix)

	check("sourcemap --watch exits cleanly", proc.stop())
end

-- 4. #9: Optional external $path whose parent folder does not exist does not stop build --watch.
do
	local projDir = WORK .. "/opt-ext-watch-proj"
	local projFile = projDir .. "/default.project.json"
	local outFile = WORK .. "/out/OptExt.rbxl"
	fs.writeDir(projDir .. "/src")
	fs.writeFile(projDir .. "/src/Main.luau", "return 1\n")
	fs.writeFile(
		projFile,
		[[{
	"name": "OptExtWatch",
	"tree": {
		"$className": "DataModel",
		"ReplicatedStorage": {
			"$className": "ReplicatedStorage",
			"Main": { "$path": "src/Main.luau" },
			"Opt": { "$path": { "optional": "../missing-ext-watch/sub/Opt.luau" } }
		}
	}
}]]
	)
	local proc = spawnWatched({ "build", projFile, "-o", outFile, "--watch" }, "stop-opt-ext")
	local ready = waitUntil(10, function()
		return fs.isFile(outFile) and isWatching(proc.lines)
	end)
	task.wait(0.2)
	local initialBytes = if ready then fs.readFile(outFile) else ""
	local watcherDied = false
	for _, line in proc.lines do
		if string.find(line, "watcher stopped", 1, true) then
			watcherDied = true
		end
	end
	check("build --watch stays alive with missing optional external $path parent", ready and not watcherDied)

	fs.writeDir(WORK .. "/missing-ext-watch/sub")
	fs.writeFile(WORK .. "/missing-ext-watch/sub/Opt.luau", 'return "opt-appeared"\n')
	local rebuilt = waitUntil(10, function()
		return fs.isFile(outFile) and fs.readFile(outFile) ~= initialBytes
	end)
	local optOk = false
	if rebuilt then
		local place = roblox.deserializePlace(fs.readFile(outFile))
		local src = findScriptSource(place, { "ReplicatedStorage", "Opt" })
		optOk = src == 'return "opt-appeared"\n'
	end
	check("build --watch picks up optional external $path when missing parent appears", rebuilt and optOk)
	check("build --watch optional external $path exits cleanly", proc.stop())
end

-- 4. CLI validation checks for new flags
do
	local projFile = WORK .. "/build-proj/default.project.json"
	local both = runCli({ "build", projFile, "-o", WORK .. "/x.rbxl", "--plugin", "Test.rbxm" })
	check("build rejects -o and --plugin together", not both.ok)

	local badExt = runCli({ "build", projFile, "--plugin", "Bad.rbxl" })
	check("build --plugin rejects non-model extension", not badExt.ok)

	local absPlugin = runCli({ "build", projFile, "--plugin", "C:/Abs.rbxm" })
	check("build --plugin rejects absolute path", not absPlugin.ok)

	local smWatchNoOut = runCli({ "sourcemap", projFile, "--watch" })
	check("sourcemap --watch requires -o", not smWatchNoOut.ok)

	local serveBoth = runCli({ "serve", projFile, "--sourcemap", "a.json", "--no-sourcemap" })
	check("serve rejects --sourcemap and --no-sourcemap together", not serveBoth.ok)
end

-- 5. The status icon of the --watch commands, with the helper in its test mode (tests/lib/tray_log.luau).
do
	local projDir = WORK .. "/tray-proj"
	local projFile = projDir .. "/default.project.json"
	fs.copy("tests/fixtures/full", projDir)
	local goodProj = fs.readFile(projFile)

	local trayDir = WORK .. "/tray-build"
	local log = trayLog.new(trayDir)
	local proc = spawnWatched(
		{ "build", projFile, "-o", WORK .. "/out/Tray.rbxl", "--watch", "--notify" },
		"stop-tray",
		log.env
	)
	check(
		"build --watch shows building, then ok",
		log.expect("applied|building|Umbilical: Fixture, build --watch, building")
			and log.expect("applied|ok|Umbilical: Fixture, build --watch, up to date"),
		log.text()
	)

	fs.writeFile(projFile, "{ broken")
	check(
		"build --watch shows a broken project as error",
		log.expect("applied|error|Umbilical: Fixture, build --watch, error: "),
		log.text()
	)
	check(
		"build --watch --notify notifies that the project broke",
		log.expect("notify|Umbilical: Fixture|The project has an error: "),
		log.text()
	)

	fs.writeFile(projFile, goodProj)
	check(
		"build --watch shows ok again",
		log.expect("applied|ok|Umbilical: Fixture, build --watch, up to date"),
		log.text()
	)
	check(
		"build --watch --notify notifies that it builds again",
		log.expect("notify|Umbilical: Fixture|The project builds again."),
		log.text()
	)
	check(
		"build --watch --notify notifies once per change, not on each build",
		log.count("< notify|") == 2,
		log.text()
	)

	log.click("stop")
	local exited = false
	task.spawn(function()
		proc.child:status()
		exited = true
	end)
	check(
		"build --watch stops from the status icon",
		waitUntil(10, function()
			return exited
		end),
		log.text()
	)
	if not exited then
		proc.stop()
	end

	local smDir = WORK .. "/tray-sourcemap"
	local smLog = trayLog.new(smDir)
	local smProc = spawnWatched(
		{ "sourcemap", projFile, "-o", WORK .. "/out/tray-sourcemap.json", "--watch" },
		"stop-tray-sm",
		smLog.env
	)
	check(
		"sourcemap --watch shows ok",
		smLog.expect("applied|ok|Umbilical: Fixture, sourcemap --watch, up to date"),
		smLog.text()
	)
	fs.writeFile(projFile, "{ broken")
	check(
		"sourcemap --watch shows error",
		smLog.expect("applied|error|Umbilical: Fixture, sourcemap --watch, error: "),
		smLog.text()
	)
	check(
		"sourcemap --watch sends no notification without --notify",
		smLog.count("< notify|") == 0,
		smLog.text()
	)
	fs.writeFile(projFile, goodProj)
	check("sourcemap --watch exits cleanly with a status icon", smProc.stop())

	local noNotify = runCli({ "build", projFile, "-o", WORK .. "/x.rbxl", "--notify" })
	check("build --notify needs --watch", not noNotify.ok)
end

if failures > 0 then
	print(`WATCH FAILED: {failures} check(s)`)
	process.exit(1)
end
print("WATCH OK")
process.exit(0)
