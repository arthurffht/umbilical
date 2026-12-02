--!strict
-- The Studio plugin against a real Roblox Studio, through Studio's official command-line interface (RunScript
-- task, hidden windows; tests/studio/studio-hidden.ps1).
--
--   lune run tests/studio.luau [--show] [--exe <umbilical.exe>]
--
-- 1. Builds a test place that differs from the files: a script missing, a stale Source, an unknown instance inside
--    a $path folder (must go) and one in Workspace (must stay, Workspace ignores unknown instances).
-- 2. Installs the plugin, starts `umbilical serve` on a test port that the place pins (Workspace.UmbilicalPort),
--    and opens the place in Studio with tests/studio/runner.luau.
-- 3. For each step (the first sync, then one change on disk at a time) the runner waits until the plugin has
--    acknowledged the revision and reports what Studio holds; it must match a fresh snapshot of the files.
--
-- The first run may show Studio's one-time prompt to let the plugin connect to 127.0.0.1: run it with --show and
-- accept it.

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local dom = require("../src/lib/dom")
local pathLib = require("../src/lib/path")
local snapshotLib = require("../src/lib/snapshot")
local wire = require("../src/lib/wire")

type Snapshot = snapshotLib.Snapshot

local SHOW = table.find(process.args, "--show") ~= nil
local exeIndex = table.find(process.args, "--exe")
local EXE = if exeIndex then process.args[exeIndex + 1] else nil
local SERVER_PORT = 34995
local HARNESS_PORT = 34996
local WORK = pathLib.absolute("build/studio-test")
local ROOT = WORK .. "/full"
local PROJECT = ROOT .. "/default.project.json"
local PLACE = WORK .. "/Test.rbxl"

local failures = 0
local function check(name: string, ok: boolean, detail: string?)
	print(`{if ok then "ok  " else "FAIL"} {name}{if detail and not ok then ": " .. detail else ""}`)
	if not ok then
		failures += 1
	end
end

local function windows(p: string): string
	return (string.gsub(p, "/", "\\"))
end

-- 1. Files and place ---------------------------------------------------------------------------------------------

if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
fs.writeDir(WORK)
fs.copy("tests/fixtures/full", ROOT)
-- Pin the test port in the place (and keep it pinned through every sync).
local projectText = fs.readFile(PROJECT)
projectText = string.gsub(
	projectText,
	'"Workspace": {\n\t\t\t"%$properties"',
	`"Workspace": \{\n\t\t\t"$attributes": \{ "UmbilicalPort": {SERVER_PORT} },\n\t\t\t"$properties"`
)
fs.writeFile(PROJECT, projectText)

local placeRoot = snapshotLib.fromProject(PROJECT)
local game = roblox.deserializePlace(dom.serialize(placeRoot, "rbxl"))
local shared = (game :: any):GetService("ReplicatedStorage").Shared
shared.Util:Destroy()
shared.Config.Source = "return 'stale source from an old build'"
local stale = roblox.Instance.new("Folder")
stale.Name = "Stale"
stale.Parent = shared
local keep = roblox.Instance.new("Part")
keep.Name = "KeepMe"
keep.Parent = (game :: any):GetService("Workspace")
fs.writeFile(PLACE, roblox.serializePlace(game))

-- 2. Plugin, server, harness -------------------------------------------------------------------------------------

local function run(args: { string }): process.ExecResult
	if EXE then
		return process.exec(EXE, args)
	end
	local full = { "run", "src/main.luau" }
	table.move(args, 1, #args, 3, full)
	return process.exec("lune", full)
end

if not EXE then
	process.exec("lune", { "run", "scripts/plugin.luau" })
end
local installed = run({ "plugin", "install" })
check("plugin installed", installed.ok, installed.stdout .. installed.stderr)

local function serverStatus(): any?
	local ok, response = pcall(net.request, `http://127.0.0.1:{SERVER_PORT}/status`)
	if ok and response.ok then
		return serde.decode("json", response.body)
	end
	return nil
end
if serverStatus() then
	print(`FAIL port {SERVER_PORT} is busy: stop that umbilical serve first`)
	process.exit(1)
end

local serveArgs = { "serve", PROJECT, "--port", tostring(SERVER_PORT) }
local serverLog: { string } = {}
local server: process.ChildProcess

-- Starts `umbilical serve` and waits until it answers.
local function startServer()
	server = if EXE
		then process.create(EXE, serveArgs)
		else process.create("lune", { "run", "src/main.luau", table.unpack(serveArgs) })
	local child = server
	task.spawn(function()
		while true do
			local chunk = child.stdout:read()
			if chunk == nil or chunk == "" then
				break
			end
			for line in string.gmatch(chunk, "[^\n]+") do
				table.insert(serverLog, line)
			end
		end
	end)
	local waited = os.clock()
	while not serverStatus() and os.clock() - waited < 20 do
		task.wait(0.05)
	end
end

-- POST /stop (a kill would only reach a Rokit shim), then wait for the port to close.
local function stopServer()
	local request: net.FetchParams = { url = `http://127.0.0.1:{SERVER_PORT}/stop`, method = "POST" }
	pcall(net.request, request)
	local started = os.clock()
	while serverStatus() and os.clock() - started < 5 do
		task.wait(0.05)
	end
	server:kill()
end

startServer()

-- What the runner must find, from a snapshot of the files.
local function skeleton(node: Snapshot): any
	local properties: { string } = {}
	for name in node.properties do
		table.insert(properties, name)
	end
	local children = {}
	for _, child in node.children do
		table.insert(children, skeleton(child))
	end
	return {
		name = node.name,
		className = node.className,
		properties = properties,
		strict = not node.ignoreUnknownInstances,
		children = children,
	}
end

-- Wire values equal, numbers within float32 precision (Studio stores most numbers as float32).
local function close(a: any, b: any): boolean
	if type(a) == "number" and type(b) == "number" then
		return math.abs(a - b) <= 1e-5 * math.max(1, math.abs(a))
	elseif type(a) == "table" and type(b) == "table" then
		for key, value in a do
			if not close(value, b[key]) then
				return false
			end
		end
		for key in b do
			if a[key] == nil then
				return false
			end
		end
		return true
	end
	return a == b
end

local function compare(
	report: any,
	node: Snapshot,
	where: string,
	out: { string },
	extras: { [string]: { string } }
)
	if report.missing then
		table.insert(out, `{where}: missing in Studio`)
		return
	end
	for name, value in node.properties do
		local expected = wire.encode(value, name)
		local actual = report.properties[name]
		local same = close(expected, actual)
		if not same and expected.Tags and actual and actual.Tags then
			-- Studio returns tags sorted.
			local a, b = table.clone(expected.Tags), table.clone(actual.Tags)
			table.sort(a)
			table.sort(b)
			same = close(a, b)
		elseif not same and expected.Color3 and actual and actual.Color3 then
			-- BasePart.Color is stored with 8 bits per channel (0.5 becomes 127/255), in Studio as in the file.
			same = true
			for i = 1, 3 do
				same = same and math.abs(expected.Color3[i] - actual.Color3[i]) <= 1 / 255
			end
		end
		if not same then
			local shown = serde.encode("json", actual)
			table.insert(out, `{where}.{name}: Studio has {string.sub(shown, 1, 120)}`)
		end
	end
	extras[where] = report.extra
	if not node.ignoreUnknownInstances and #report.extra > 0 then
		table.insert(out, `{where}: unexpected children in Studio: {table.concat(report.extra, ", ")}`)
	end
	for i, child in node.children do
		compare(report.children[i], child, `{where}.{child.name}`, out, extras)
	end
end

type Step = { name: string, mutate: (() -> ())?, restart: boolean? }

local function write(file: string, contents: string)
	local full = ROOT .. "/" .. file
	local parent = pathLib.parent(full)
	if not fs.isDir(parent) then
		fs.writeDir(parent)
	end
	fs.writeFile(full, contents)
end

local steps: { Step } = {
	{ name = "first sync fixes the place (missing script, stale Source, unknown instance)" },
	{
		name = "edit a script",
		mutate = function()
			write("src/shared/Util.luau", "return { edited = true }\n")
		end,
	},
	{
		name = "add a folder with scripts",
		mutate = function()
			write("src/shared/Pack/A.luau", "return 'a'\n")
			write("src/shared/Pack/B.server.luau", "print('b')\n")
		end,
	},
	{
		name = "delete a folder",
		mutate = function()
			fs.removeDir(ROOT .. "/src/shared/Pack")
		end,
	},
	{
		name = "attributes from a meta file",
		mutate = function()
			write("src/shared/Mod.meta.json", '{ "attributes": { "Version": 3, "Added": "yes" } }\n')
		end,
	},
	{
		name = "project property",
		mutate = function()
			fs.writeFile(PROJECT, (string.gsub(fs.readFile(PROJECT), '"Gravity": 100', '"Gravity": 50')))
		end,
	},
	{
		name = "init script removed (ModuleScript becomes Folder)",
		mutate = function()
			fs.removeFile(ROOT .. "/src/shared/Lib/init.luau")
		end,
	},
	{
		name = "server restart: the plugin reconnects by itself and resyncs a change made meanwhile",
		restart = true,
		mutate = function()
			stopServer()
			write("src/shared/Util.luau", "return 'changed while the server was down'\n")
			startServer()
		end,
	},
}

local current: any = { ready = false }
local reports: { [number]: any } = {}

local harness = net.serve(HARNESS_PORT, {
	address = "http://127.0.0.1",
	handleRequest = function(request)
		if request.path == "/step" then
			return { status = 200, body = serde.encode("json", current) }
		elseif request.path == "/report" and request.method == "POST" then
			local report = serde.decode("json", request.body)
			reports[report.step] = report
			return { status = 200, body = "{}" }
		end
		return { status = 404, body = "" }
	end,
})

-- 3. Studio ------------------------------------------------------------------------------------------------------

local runnerText = fs.readFile("tests/studio/runner.luau")
runnerText = string.gsub(runnerText, "__HARNESS_PORT__", tostring(HARNESS_PORT))
runnerText = string.gsub(runnerText, "__SERVER_PORT__", tostring(SERVER_PORT))
fs.writeFile(WORK .. "/runner.luau", runnerText)

local studioOut: string? = nil
local studioStarted = os.clock()
task.spawn(function()
	local params = {
		"-NoProfile",
		"-ExecutionPolicy",
		"Bypass",
		"-File",
		windows(pathLib.absolute("tests/studio/studio-hidden.ps1")),
		"-Place",
		windows(PLACE),
		"-Script",
		windows(WORK .. "/runner.luau"),
		"-Out",
		windows(WORK .. "/studio-output.log"),
		"-TimeoutSec",
		"300",
	}
	if SHOW then
		table.insert(params, "-Show")
	end
	local result = process.exec("powershell", params)
	studioOut = result.stdout .. result.stderr
end)

local function lastRevision(): number
	local status = serverStatus()
	return if status then status.revision else 0
end

local stepTimes: { number } = {}
for index, step in steps do
	local n = index - 1
	local before = lastRevision()
	local mutatedAt = os.clock()
	if step.mutate then
		current = { ready = false }
		step.mutate()
		local started = os.clock()
		while not step.restart and lastRevision() <= before and os.clock() - started < 10 do
			task.wait(0.05)
		end
	end
	current = {
		ready = true,
		step = n,
		revision = lastRevision(),
		expected = skeleton((snapshotLib.fromProject(PROJECT))),
	}
	local limit = if n == 0 then 240 else 30
	local started = os.clock()
	while reports[n] == nil and os.clock() - started < limit and studioOut == nil do
		task.wait(0.05)
	end
	local report = reports[n]
	if not report then
		check(step.name, false, if studioOut then "Studio exited: " .. studioOut else "no report from Studio")
		break
	end
	local diffs: { string } = {}
	local extras: { [string]: { string } } = {}
	compare(report.tree, (snapshotLib.fromProject(PROJECT)), "game", diffs, extras)
	if n == 0 then
		table.insert(stepTimes, os.clock() - studioStarted)
		check(
			string.format("Studio connected and synced %.0f s after launch", os.clock() - studioStarted),
			report.acked
		)
		local workspaceExtras = extras["game.Workspace"] or {}
		check("unknown instance in Workspace kept", table.find(workspaceExtras, "KeepMe") ~= nil)
	else
		table.insert(stepTimes, report.seconds)
	end
	check(
		string.format("%s (in Studio %.0f ms after the change)", step.name, (os.clock() - mutatedAt) * 1000),
		report.acked and #diffs == 0,
		if not report.acked
			then "the plugin never acknowledged"
			else table.concat(diffs, "; ", 1, math.min(#diffs, 6))
	)
end

current = { done = true }
local closing = os.clock()
while studioOut == nil and os.clock() - closing < 60 do
	task.wait(0.1)
end
check("Studio closed", studioOut ~= nil, "still running after 60 s")
print("studio: " .. (string.match(studioOut or "", "STUDIO [^\r\n]*") or tostring(studioOut)))

local status = serverStatus()
for _, client in (if status then status.clients else {}) do
	check(
		`client {client.client} reported no apply errors`,
		#client.errors == 0,
		table.concat(client.errors, "; ")
	)
end

stopServer()
harness:stop()

local logPath = WORK .. "/studio-output.log"
if fs.isFile(logPath) then
	for line in string.gmatch(fs.readFile(logPath), "[^\r\n]+") do
		if string.find(line, "[Umbilical]", 1, true) then
			print("  studio: " .. line)
		end
	end
end
if failures > 0 then
	print("--- server log")
	for _, line in serverLog do
		print("  " .. line)
	end
	print(`STUDIO FAILED: {failures} check(s)`)
	process.exit(1)
end
print("STUDIO OK")
process.exit(0)
