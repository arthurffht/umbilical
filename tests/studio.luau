--!strict
-- The Studio plugin against a real Roblox Studio, through Studio's official command-line interface (RunScript
-- task, hidden windows via `umbilical-native studio`).
--
--   lune run tests/studio.luau [--show] [--exe <umbilical.exe>] [--project <file.project.json>]
--
-- --project tests a copy of another project (e.g. Subframe) instead of tests/fixtures/full, with generic changes.
--
-- 1. Builds a test place that differs from the files: a module missing, a stale Source, an unknown instance inside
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
local studioRunner = require("../src/lib/studio_runner")
local tree = require("../src/lib/tree")
local values = require("../src/lib/values")
local wire = require("../src/lib/wire")

type Snapshot = snapshotLib.Snapshot

-- Only one Studio test on this machine at a time (other checkouts share Studio's plugin folder).
local studioLock = require("./lib/studio_lock")
local releaseLock = studioLock.acquire("tests/studio.luau")
local function exitTest(code: number): never
	releaseLock()
	return process.exit(code)
end

local SHOW = table.find(process.args, "--show") ~= nil
local exeIndex = table.find(process.args, "--exe")
local EXE = if exeIndex then process.args[exeIndex + 1] else nil
local SERVER_PORT = 35100 + ((os.time() * 2) % 400)
local HARNESS_PORT = SERVER_PORT + 1
local STAMP = string.format("%d-%d", os.time(), math.floor((os.clock() % 1000) * 1000))
local WORK = pathLib.absolute(`build/studio-runs/run-{STAMP}`)
local ROOT = WORK .. "/full"

local PLACE = WORK .. "/Test.rbxl"

local failures = 0
local function check(name: string, ok: boolean, detail: string?)
	print(`{if ok then "ok  " else "FAIL"} {name}{if detail and not ok then ": " .. detail else ""}`)
	if not ok then
		failures += 1
	end
end

-- 1. Files and place ---------------------------------------------------------------------------------------------

-- `--project <file>`: test that project (copied, so its files can be changed) instead of the fixture.
local projectIndex = table.find(process.args, "--project")
local SOURCE_PROJECT = if projectIndex then pathLib.absolute(process.args[projectIndex + 1]) else nil
local FIXTURE = SOURCE_PROJECT == nil
local PROJECT = ROOT
	.. "/"
	.. (if SOURCE_PROJECT then pathLib.fileName(SOURCE_PROJECT) else "default.project.json")

if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
fs.writeDir(WORK)
if SOURCE_PROJECT then
	-- Everything next to the project file except hidden folders and build output.
	fs.writeDir(ROOT)
	local folder = pathLib.parent(SOURCE_PROJECT)
	for _, entry in fs.readDir(folder) do
		if string.sub(entry, 1, 1) ~= "." and entry ~= "build" then
			fs.copy(folder .. "/" .. entry, ROOT .. "/" .. entry)
		end
	end
else
	fs.copy("tests/fixtures/full", ROOT)
end

-- The place differs from the files: the first ModuleScript inside a $path folder is missing, the second has a stale
-- Source, that folder holds an unknown instance, and Workspace holds one too (kept: it ignores unknown instances).
-- The place pins the test port (Workspace.UmbilicalPort), so no other Studio syncs from this server.
type Candidate = { names: { string }, node: Snapshot }
local candidates: { Candidate } = {}
local function collect(node: Snapshot, names: { string }, strict: boolean)
	if node.className == "ModuleScript" and strict and #candidates < 2 then
		table.insert(candidates, { names = names, node = node })
	end
	for _, child in node.children do
		local childNames = table.clone(names)
		table.insert(childNames, child.name)
		collect(child, childNames, not node.ignoreUnknownInstances)
	end
end
local placeRoot = snapshotLib.fromProject(PROJECT)
collect(placeRoot, {}, false)
assert(#candidates == 2, "the project needs two ModuleScripts inside $path folders")

local game = roblox.deserializePlace(dom.serialize(placeRoot, "rbxl"))
local function find(names: { string }): roblox.Instance
	local current: roblox.Instance = game
	for _, name in names do
		current = assert(current:FindFirstChild(name), "not in the place: " .. table.concat(names, "."))
	end
	return current
end
local missing = find(candidates[1].names)
local container = assert(missing.Parent)
missing:Destroy()
local staleScript = find(candidates[2].names);
(staleScript :: any).Source = "return 'stale source from an old build'"
local stale = roblox.Instance.new("Folder")
stale.Name = "Stale"
stale.Parent = container
local workspaceService = (game :: any):GetService("Workspace")
local keep = roblox.Instance.new("Part")
keep.Name = "KeepMe"
keep.Parent = workspaceService
workspaceService:SetAttribute("UmbilicalPort", SERVER_PORT)
if FIXTURE then
	-- Replace Box with a blank Model and remove JoinWeld so the first sync must resolve and apply their Refs.
	find({ "Workspace", "Box" }):Destroy()
	local freshBox = roblox.Instance.new("Model")
	freshBox.Name = "Box"
	freshBox.Parent = workspaceService
	find({ "ReplicatedStorage", "Shared", "JoinWeld" }):Destroy()
end
fs.writeFile(PLACE, roblox.serializePlace(game))
print(
	`place: {table.concat(candidates[1].names, ".")} removed, {table.concat(candidates[2].names, ".")} stale, Stale added`
)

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

local function serverStatusAt(port: number): any?
	local ok, response = pcall(net.request, `http://127.0.0.1:{port}/status`)
	if ok and response.ok then
		return serde.decode("json", response.body)
	end
	return nil
end

local function serverStatus(): any?
	return serverStatusAt(SERVER_PORT)
end
if serverStatus() then
	print(`FAIL port {SERVER_PORT} is busy: stop that umbilical serve first`)
	exitTest(1)
end

local serveArgs = { "serve", PROJECT, "--port", tostring(SERVER_PORT) }
local serverLog: { string } = {}
local server: process.ChildProcess

-- Starts `umbilical serve` on `port` and waits until it answers.
local function startServerOn(port: number, args: { string }, logs: { string }): process.ChildProcess
	-- No status icon while testing.
	local noTray = { env = { UMBILICAL_NO_TRAY = "1" } }
	local proc = if EXE
		then process.create(EXE, args, noTray)
		else process.create("lune", { "run", "src/main.luau", table.unpack(args) }, noTray)
	task.spawn(function()
		while true do
			local chunk = proc.stdout:read()
			if chunk == nil or chunk == "" then
				break
			end
			for line in string.gmatch(chunk, "[^\n]+") do
				table.insert(logs, line)
			end
		end
	end)
	local waited = os.clock()
	while not serverStatusAt(port) and os.clock() - waited < 20 do
		task.wait(0.05)
	end
	return proc
end

-- POST /stop (a kill would only reach a Rokit shim), then wait for the port to close.
local function stopServerOn(proc: process.ChildProcess, port: number)
	local request: net.FetchParams = {
		url = `http://127.0.0.1:{port}/stop`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = "{}",
	}
	pcall(net.request, request)
	local started = os.clock()
	while serverStatusAt(port) and os.clock() - started < 5 do
		task.wait(0.05)
	end
	proc:kill()
end

local function startServer()
	server = startServerOn(SERVER_PORT, serveArgs, serverLog)
end

local function stopServer()
	stopServerOn(server, SERVER_PORT)
end

startServer()

local function buildPathMap(root: Snapshot, mount: string?): { [Snapshot]: string }
	local paths: { [Snapshot]: string } = {}
	local function visit(node: Snapshot, path: string)
		paths[node] = path
		for _, child in node.children do
			local childPath = if path == "" then child.name else path .. "." .. child.name
			visit(child, childPath)
		end
	end
	if mount == "ServerStorage" then
		visit(root, "ServerStorage." .. root.name)
	else
		paths[root] = "game"
		for _, child in root.children do
			visit(child, child.name)
		end
	end
	return paths
end

local function countRefs(refs: { [Snapshot]: { [string]: Snapshot } }): number
	local total = 0
	for _, nodeRefs in refs do
		for _ in nodeRefs do
			total += 1
		end
	end
	return total
end

-- What the runner must find, from a snapshot of the files.
local function skeleton(node: Snapshot, refs: { [Snapshot]: { [string]: Snapshot } }): any
	local properties: { string } = {}
	local seen: { [string]: boolean } = {}
	for name in node.properties do
		-- NotScriptable properties come from the place file; Studio scripts can neither set nor read them.
		if values.isScriptable(node.className, name) then
			table.insert(properties, name)
			seen[name] = true
		end
	end
	local nodeRefs = refs[node]
	if nodeRefs then
		for propName in nodeRefs do
			if not seen[propName] and values.isScriptable(node.className, propName) then
				table.insert(properties, propName)
				seen[propName] = true
			end
		end
	end
	local children = {}
	for _, child in node.children do
		table.insert(children, skeleton(child, refs))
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
	extras: { [string]: { string } },
	refs: { [Snapshot]: { [string]: Snapshot } },
	pathBySnap: { [Snapshot]: string }
)
	if report.missing then
		table.insert(out, `{where}: missing in Studio`)
		return
	end
	if report.className ~= node.className then
		table.insert(out, `{where}: class {tostring(report.className)} ~= {node.className}`)
		return
	end
	local nodeRefs = refs[node]
	for name, value in node.properties do
		if not values.isScriptable(node.className, name) then
			continue
		end
		if nodeRefs and nodeRefs[name] then
			continue
		end
		local expected = wire.encode(value, name)
		local actual = report.properties[name]
		if
			where == "game.Workspace"
			and name == "Attributes"
			and type(actual) == "table"
			and type(actual.Attributes) == "table"
		then
			local filtered = table.clone(actual.Attributes)
			for k in actual.Attributes do
				if
					string.sub(k, 1, 9) == "Umbilical"
					and (not expected.Attributes or expected.Attributes[k] == nil)
				then
					filtered[k] = nil
				end
			end
			actual = { Attributes = filtered }
		end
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
	if nodeRefs then
		for propName, targetSnap in nodeRefs do
			if not values.isScriptable(node.className, propName) then
				continue
			end
			local expectedPath = pathBySnap[targetSnap]
			local actual = report.properties[propName]
			local actualPath = if type(actual) == "table" then actual.Ref else nil
			if actualPath ~= expectedPath then
				local shown = serde.encode("json", actual)
				table.insert(
					out,
					`{where}.{propName}: expected Ref {tostring(expectedPath)}, Studio has {string.sub(
						shown,
						1,
						120
					)}`
				)
			end
		end
	end
	extras[where] = report.extra
	if not node.ignoreUnknownInstances and #report.extra > 0 then
		table.insert(out, `{where}: unexpected children in Studio: {table.concat(report.extra, ", ")}`)
	end
	for i, child in node.children do
		compare(report.children[i], child, `{where}.{child.name}`, out, extras, refs, pathBySnap)
	end
end

local function compareSnapshot(
	reportTree: any,
	projectFile: string,
	mount: string?
): ({ string }, { [string]: { string } }, number)
	local disk = snapshotLib.fromProject(projectFile)
	local refs = tree.refTargets(disk)
	local pathBySnap = buildPathMap(disk, mount)
	local diffs: { string } = {}
	local extras: { [string]: { string } } = {}
	local where = if mount == "ServerStorage" then "ServerStorage." .. disk.name else "game"
	compare(reportTree, disk, where, diffs, extras, refs, pathBySnap)
	return diffs, extras, countRefs(refs)
end

type Step =
	{ name: string, mutate: (() -> ())?, restart: boolean?, minRefs: number?, afterCheck: (() -> ())? }

local function write(file: string, contents: string)
	local full = ROOT .. "/" .. file
	local parent = pathLib.parent(full)
	if not fs.isDir(parent) then
		fs.writeDir(parent)
	end
	fs.writeFile(full, contents)
end

local STARTER_PLAYER_BLOCK = '\t\t"StarterPlayer": {\n'
	.. '\t\t\t"$properties": { "CameraMaxZoomDistance": 64 },\n'
	.. '\t\t\t"StarterPlayerScripts": {\n'
	.. '\t\t\t\t"Client": { "$path": "src/client" },\n'
	.. "\t\t\t},\n"
	.. "\t\t},\n"

local function readProjectNormalized(): string
	return (string.gsub(fs.readFile(PROJECT), "\r\n", "\n"))
end

local fixtureSteps: { Step } = {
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
		name = "change Rojo_Target_ attribute to move a Ref property",
		mutate = function()
			local updated, count = string.gsub(
				fs.readFile(PROJECT),
				'"Rojo_Target_PrimaryPart": "box%-primary"',
				'"Rojo_Target_PrimaryPart": "box-alt"'
			)
			assert(count == 1, "expected Rojo_Target_PrimaryPart in project file")
			fs.writeFile(PROJECT, updated)
		end,
	},
	{
		name = "add forward ref and target in the same patch",
		minRefs = 5,
		mutate = function()
			write(
				"src/shared/ForwardRef.model.json",
				[[{
	"className": "Model",
	"attributes": {
		"Rojo_Target_PrimaryPart": "fwd-target-part"
	},
	"children": [
		{
			"name": "APointer",
			"className": "ObjectValue",
			"attributes": {
				"Rojo_Target_Value": "fwd-target-part"
			}
		},
		{
			"name": "ZTarget",
			"className": "Part",
			"attributes": {
				"Rojo_Id": "fwd-target-part"
			}
		}
	]
}
]]
			)
		end,
	},
	{
		name = "workspace attributes added (preserves UmbilicalPort)",
		mutate = function()
			local updated, count = string.gsub(
				readProjectNormalized(),
				'"$properties": { "Gravity": 50, "StreamingEnabled": true, "UseFixedSimulation": "Enabled" },',
				'"$properties": { "Gravity": 50, "StreamingEnabled": true, "UseFixedSimulation": "Enabled" }, "$attributes": { "TestWsAttr": "keepme" },'
			)
			assert(count == 1, "expected Workspace properties in project")
			fs.writeFile(PROJECT, updated)
		end,
	},
	{
		name = "workspace attributes reset cleanly (service reset)",
		mutate = function()
			local updated, count =
				string.gsub(readProjectNormalized(), ', "$attributes": { "TestWsAttr": "keepme" }', "")
			assert(count == 1, "expected TestWsAttr in project")
			fs.writeFile(PROJECT, updated)
		end,
	},
	{
		name = "big batch add (80 scripts, yielding + ChangeHistoryService)",
		mutate = function()
			for i = 1, 80 do
				write(`src/shared/BigBatch/M{i}.luau`, `return {i}\n`)
			end
		end,
	},
	{
		name = "big batch delete (80 scripts)",
		mutate = function()
			fs.removeDir(ROOT .. "/src/shared/BigBatch")
		end,
	},
	{
		name = "Axes, Faces, and Ray properties sync via Wire.luau",
		mutate = function()
			write(
				"src/shared/WireTypes.model.json",
				[[{
	"className": "Folder",
	"children": [
		{ "name": "Arc", "className": "ArcHandles", "properties": { "Axes": { "Axes": ["X", "Z"] } } },
		{ "name": "Face", "className": "Handles", "properties": { "Faces": { "Faces": ["Front", "Top"] } } },
		{ "name": "RayVal", "className": "RayValue", "properties": { "Value": { "Ray": { "origin": [1, 2, 3], "direction": [0, 1, 0] } } } }
	]
}
]]
			)
		end,
	},
	{
		name = "remove StarterPlayer service clears managed children without error",
		mutate = function()
			local text = readProjectNormalized()
			local updated, count = string.gsub(text, STARTER_PLAYER_BLOCK, "")
			assert(count == 1, "expected StarterPlayer block in project")
			fs.writeFile(PROJECT, updated)
		end,
		afterCheck = function()
			local req: net.FetchParams = {
				url = `http://127.0.0.1:{SERVER_PORT}/tree`,
				method = "POST",
				headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
				body = '{"path":"StarterPlayer.StarterPlayerScripts","depth":1}',
			}
			local okReq, res = pcall(net.request, req)
			local okDec, data = pcall(serde.decode, "json" :: "json", if okReq then res.body else "{}")
			local hasClient = false
			if okReq and res.ok and okDec and data.tree and data.tree.root and data.tree.root.children then
				for _, child in data.tree.root.children do
					if child.name == "Client" then
						hasClient = true
					end
				end
			end
			check(
				"StarterPlayer removal cleared StarterPlayerScripts.Client",
				okReq and res.ok and okDec and not hasClient,
				if okReq then res.body else tostring(res)
			)
		end,
	},
	{
		name = "restore StarterPlayer service hydrates StarterPlayerScripts cleanly",
		mutate = function()
			local text = readProjectNormalized()
			local updated, count =
				string.gsub(text, '\t\t"StarterGui": {', STARTER_PLAYER_BLOCK .. '\t\t"StarterGui": {')
			assert(count == 1, "expected StarterGui block in project")
			fs.writeFile(PROJECT, updated)
		end,
	},
	{
		name = "set Lighting.Brightness and ReplicatedStorage attribute",
		mutate = function()
			local text = readProjectNormalized()
			text = string.gsub(
				text,
				'"ClockTime": 14, "Ambient": %[0.2, 0.2, 0.2%]',
				'"ClockTime": 14, "Ambient": [0.2, 0.2, 0.2], "Brightness": 5'
			)
			text = string.gsub(
				text,
				'"ReplicatedStorage": {\n',
				'"ReplicatedStorage": {\n\t\t\t"$attributes": { "TempAttr": 42 },\n'
			)
			fs.writeFile(PROJECT, text)
		end,
	},
	{
		name = "reset Lighting.Brightness and ReplicatedStorage last attribute cleanly",
		mutate = function()
			local text = readProjectNormalized()
			text = string.gsub(text, ', "Brightness": 5', "")
			text = string.gsub(text, '\t\t\t"$attributes": { "TempAttr": 42 },\n', "")
			fs.writeFile(PROJECT, text)
		end,
	},
	{
		name = "add .rbxm with non-finite inf values (#3)",
		mutate = function()
			local infXml = '<roblox version="4">'
				.. '<Item class="Folder" referent="0"><Properties><string name="Name">InfFolder</string></Properties>'
				.. '<Item class="BodyVelocity" referent="1"><Properties><string name="Name">BV</string>'
				.. '<Vector3 name="MaxForce"><X>INF</X><Y>INF</Y><Z>INF</Z></Vector3></Properties></Item>'
				.. '<Item class="NumberValue" referent="2"><Properties><string name="Name">InfNum</string>'
				.. '<double name="Value">INF</double></Properties></Item>'
				.. "</Item></roblox>"
			local infInst = roblox.deserializeModel(infXml)[1]
			write("src/shared/InfProps.rbxm", roblox.serializeModel({ infInst }, false))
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

-- With --project: changes next to the second module's file (no knowledge of that project needed).
local scriptFile = candidates[2].node.relevantPaths[1]
local newFile = pathLib.join(pathLib.parent(scriptFile), "UmbilicalStudioTest.luau")
local projectSteps: { Step } = {
	{ name = "first sync fixes the place (missing script, stale Source, unknown instance)" },
	{
		name = "edit a script",
		mutate = function()
			fs.writeFile(scriptFile, fs.readFile(scriptFile) .. "\n-- edited by tests/studio.luau\n")
		end,
	},
	{
		name = "add a script",
		mutate = function()
			fs.writeFile(newFile, "return 'added by tests/studio.luau'\n")
		end,
	},
	{
		name = "delete that script",
		mutate = function()
			fs.removeFile(newFile)
		end,
	},
}
local steps: { Step } = if FIXTURE then fixtureSteps else projectSteps

type Harness = {
	setCurrent: (value: any) -> (),
	getReport: (step: number) -> any?,
	stop: () -> (),
}

local function startHarness(port: number): Harness
	local state: any = { ready = false }
	local stepReports: { [number]: any } = {}
	local serverHandle = net.serve(port, {
		address = "http://127.0.0.1",
		handleRequest = function(request)
			if request.path == "/step" then
				return { status = 200, body = serde.encode("json", state) }
			elseif request.path == "/report" and request.method == "POST" then
				local report = serde.decode("json", request.body)
				stepReports[report.step] = report
				return { status = 200, body = "{}" }
			end
			return { status = 404, body = "" }
		end,
	})
	return {
		setCurrent = function(value: any)
			state = value
		end,
		getReport = function(step: number): any?
			return stepReports[step]
		end,
		stop = function()
			serverHandle:stop()
		end,
	}
end

local function launchStudio(
	workDir: string,
	placeFile: string,
	harnessPort: number,
	serverPort: number
): () -> string?
	local runnerText = fs.readFile("tests/studio/runner.luau")
	runnerText = string.gsub(runnerText, "__HARNESS_PORT__", tostring(harnessPort))
	runnerText = string.gsub(runnerText, "__SERVER_PORT__", tostring(serverPort))
	local runnerFile = workDir .. "/runner.luau"
	fs.writeFile(runnerFile, runnerText)

	local output: string? = nil
	task.spawn(function()
		local result = studioRunner.run({
			place = placeFile,
			script = runnerFile,
			out = workDir .. "/studio-output.log",
			timeout = 300,
			show = SHOW,
		})
		output = result.summary
	end)
	return function(): string?
		return output
	end
end

local function runStepList(
	stepList: { Step },
	projectFile: string,
	serverPort: number,
	mount: string?,
	harness: Harness,
	studioOutFn: () -> string?,
	studioStarted: number,
	onFirstSync: ((report: any, extras: { [string]: { string } }, refCount: number) -> ())?
)
	local function rev(): number
		local status = serverStatusAt(serverPort)
		return if status then status.revision else 0
	end
	for index, step in stepList do
		local n = index - 1
		local before = rev()
		local mutatedAt = os.clock()
		if step.mutate then
			harness.setCurrent({ ready = false })
			step.mutate()
			local started = os.clock()
			while not step.restart and rev() <= before and os.clock() - started < 10 do
				task.wait(0.05)
			end
			if not step.restart and rev() <= before then
				check(`{step.name} triggered a server revision`, false, `revision stayed at {before}`)
			end
		end
		local disk = snapshotLib.fromProject(projectFile)
		local refs = tree.refTargets(disk)
		harness.setCurrent({
			ready = true,
			step = n,
			revision = rev(),
			mount = mount,
			expected = skeleton(disk, refs),
		})
		local limit = if n == 0 then 240 else 30
		local started = os.clock()
		while harness.getReport(n) == nil and os.clock() - started < limit and studioOutFn() == nil do
			task.wait(0.05)
		end
		local report = harness.getReport(n)
		if not report then
			local out = studioOutFn()
			check(step.name, false, if out then "Studio exited: " .. out else "no report from Studio")
			break
		end
		local diffs, extras, refCount = compareSnapshot(report.tree, projectFile, mount)
		if n == 0 then
			check(
				string.format("Studio connected and synced %.0f s after launch", os.clock() - studioStarted),
				report.acked
			)
			if onFirstSync then
				onFirstSync(report, extras, refCount)
			end
		end
		if step.minRefs then
			check(`{step.name} checked >= {step.minRefs} Ref(s)`, refCount >= step.minRefs, `got {refCount}`)
		end
		local stepStatus = serverStatusAt(serverPort)
		local stepApplyErrors: { string } = {}
		for _, client in (if stepStatus then stepStatus.clients else {}) do
			for _, err in (client.errors or {}) do
				table.insert(stepApplyErrors, err)
			end
		end
		check(
			string.format(
				"%s (in Studio %.0f ms after the change)",
				step.name,
				(os.clock() - mutatedAt) * 1000
			),
			report.acked and #diffs == 0 and #stepApplyErrors == 0,
			if not report.acked
				then "the plugin never acknowledged"
				elseif #stepApplyErrors > 0 then "apply errors: " .. table.concat(stepApplyErrors, "; ")
				else table.concat(diffs, "; ", 1, math.min(#diffs, 6))
		)
		if step.afterCheck then
			step.afterCheck()
		end
	end
end

local harness = startHarness(HARNESS_PORT)

-- 3. Studio ------------------------------------------------------------------------------------------------------

local studioStarted = os.clock()
local getStudioOut = launchStudio(WORK, PLACE, HARNESS_PORT, SERVER_PORT)

runStepList(
	steps,
	PROJECT,
	SERVER_PORT,
	"game",
	harness,
	getStudioOut,
	studioStarted,
	function(_report, extras, refCount)
		local workspaceExtras = extras["game.Workspace"] or {}
		check("unknown instance in Workspace kept", table.find(workspaceExtras, "KeepMe") ~= nil)
		if FIXTURE then
			check("first sync resolved Ref properties in Studio", refCount >= 3)
		end
	end
)
local studioOut = getStudioOut()

-- Phase 3 checks against the real connected Studio (fixture mode).
if FIXTURE and studioOut == nil then
	local baseUrl = `http://127.0.0.1:{SERVER_PORT}`
	local function postJson(url: string, body: { [string]: any }): (boolean, any)
		local req: net.FetchParams = {
			url = url,
			method = "POST",
			headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
			body = serde.encode("json", body),
		}
		local ok, res = pcall(net.request, req)
		if not ok then
			return false, { error = tostring(res) }
		end
		local okDec, data = pcall(serde.decode, "json" :: "json", res.body)
		return res.ok, if okDec then data else { error = res.body }
	end

	-- 1. Log streaming from Studio Output
	task.wait(0.3)
	do
		local res = net.request(baseUrl .. "/logs?contains=connected")
		local data = serde.decode("json", res.body)
		check(
			"Phase 3: Studio Output logs stream to GET /logs",
			res.ok and type(data.entries) == "table" and #data.entries >= 1,
			res.body
		)
	end

	-- 2. Live DataModel tree inspection
	do
		local okTree, data = postJson(baseUrl .. "/tree", {
			path = "ReplicatedStorage.Shared",
			depth = 2,
			includeProperties = true,
		})
		local foundMod = false
		if okTree and data.ok and data.tree and data.tree.root and data.tree.root.children then
			for _, child in data.tree.root.children do
				if child.name == "Mod" and child.attributes and child.attributes.Version == 3 then
					foundMod = true
				end
			end
		end
		check(
			"Phase 3: POST /tree inspects live Studio DataModel and attributes",
			foundMod,
			serde.encode("json", data)
		)

		local okOne, oneData = postJson(baseUrl .. "/tree", {
			path = "ReplicatedStorage.Shared.Util",
			depth = 0,
		})
		local hasSource = okOne
			and oneData.ok
			and oneData.tree
			and oneData.tree.root
			and oneData.tree.root.properties
			and string.find(
					tostring(oneData.tree.root.properties.Source or ""),
					"changed while the server was down",
					1,
					true
				)
				~= nil
		check(
			"Phase 3: POST /tree depth=0 returns full Script Source",
			hasSource,
			serde.encode("json", oneData)
		)
	end

	-- 3. Edit-mode Luau eval (success, output capture, compile error, runtime error)
	do
		local okEval, data = postJson(baseUrl .. "/eval", {
			code = [[
				print("umbilical-eval-hello")
				warn("umbilical-eval-warn")
				local util = require(game.ReplicatedStorage.Shared.Util:Clone())
				return { answer = 42, gravity = workspace.Gravity, util = util }
			]],
		})
		local goodVal = okEval
			and data.ok
			and data.result
			and type(data.result.value) == "table"
			and data.result.value.answer == 42
			and data.result.value.gravity == 50
			and data.result.value.util == "changed while the server was down"
			and type(data.result.output) == "table"
			and #data.result.output >= 2
		check(
			"Phase 3: POST /eval executes Luau in Edit mode and captures output",
			goodVal,
			serde.encode("json", data)
		)

		task.wait(0.25)
		local logRes = net.request(baseUrl .. "/logs?level=warning&contains=umbilical-eval-warn")
		local logData = serde.decode("json", logRes.body)
		check(
			"Phase 3: warn() from eval arrives in filtered /logs",
			logRes.ok and type(logData.entries) == "table" and #logData.entries >= 1,
			logRes.body
		)

		local okSyntax, synData = postJson(baseUrl .. "/eval", { code = "local broken =" })
		check(
			"Phase 3: POST /eval reports compile errors cleanly",
			not okSyntax and string.find(tostring(synData.error or ""), "compile error", 1, true) ~= nil,
			serde.encode("json", synData)
		)

		local okRuntime, rtData = postJson(baseUrl .. "/eval", { code = 'error("deliberate-boom")' })
		check(
			"Phase 3: POST /eval reports runtime errors cleanly",
			not okRuntime and string.find(tostring(rtData.error or ""), "deliberate-boom", 1, true) ~= nil,
			serde.encode("json", rtData)
		)

		-- Verify service property reset actually restored Lighting.Brightness and zero apply errors occurred.
		local okReset, resetData = postJson(baseUrl .. "/eval", {
			code = [[
				return {
					brightness = game:GetService("Lighting").Brightness,
					tempAttr = game:GetService("ReplicatedStorage"):GetAttribute("TempAttr"),
				}
			]],
		})
		local stCheck = serverStatus()
		local zeroApplyErrors = stCheck ~= nil and #stCheck.clients >= 1 and #stCheck.clients[1].errors == 0
		check(
			"Audit: service property reset restored Lighting.Brightness and ReplicatedStorage attributes with 0 errors",
			okReset
				and resetData.ok
				and resetData.result.value.brightness ~= 5
				and resetData.result.value.tempAttr == nil
				and zeroApplyErrors,
			serde.encode("json", { resetData = resetData, status = stCheck })
		)

		-- Non-UTF-8 output: eval must return promptly (not timeout) and logs must not stall behind bad bytes.
		local okUtf8, utf8Data =
			postJson(baseUrl .. "/eval", { code = "return string.char(255)", timeout = 5 })
		check(
			"Audit: POST /eval handles non-UTF-8 return value without timing out",
			okUtf8 and utf8Data.ok == true and type(utf8Data.result.value) == "string",
			serde.encode("json", utf8Data)
		)

		local okLogUtf8, logUtf8Data = postJson(baseUrl .. "/eval", {
			code = [[
				print("bad-utf8:" .. string.char(255))
				print("after-bad-utf8")
				return true
			]],
			timeout = 5,
		})
		task.wait(0.35)
		local afterBadRes = net.request(baseUrl .. "/logs?contains=after-bad-utf8")
		local afterBadData = serde.decode("json", afterBadRes.body)
		check(
			"Audit: non-UTF-8 log line is sanitized/dropped so subsequent logs still stream to /logs",
			okLogUtf8
				and logUtf8Data.ok == true
				and afterBadRes.ok
				and type(afterBadData.entries) == "table"
				and #afterBadData.entries >= 1,
			afterBadRes.body
		)
	end

	-- 4. `umbilical test --open` with Edit eval + real Play Solo (StudioTestService:ExecutePlayModeAsync)
	do
		write(
			"src/server/PlaytestEcho.server.luau",
			[[
local RunService = game:GetService("RunService")
local StudioTestService = game:GetService("StudioTestService")
local ok, args = pcall(function()
	return StudioTestService:GetTestArgs()
end)
if ok and type(args) == "table" and args.umbilicalTest == true then
	print("PLAYTEST_MARKER_" .. tostring(args.token))
	StudioTestService:EndTest({
		status = "ok",
		echo = args.token,
		isServer = RunService:IsServer(),
	})
end
]]
		)
		-- Give watcher + Studio sync a moment; `umbilical test --open` also waits on /sync/wait.
		task.wait(0.3)
		local testRes = run({
			"test",
			"--open",
			"--port",
			tostring(SERVER_PORT),
			"--eval",
			'return { ok = true, checked = "open-mode" }',
			"--playtest",
			'{"umbilicalTest":true,"token":"pit-lane-42"}',
			"--json",
		})
		local okDec, rep = pcall(serde.decode, "json" :: "json", testRes.stdout)
		local openOk = testRes.ok
			and okDec
			and rep.ok == true
			and rep.mode == "open"
			and #rep.steps == 2
			and rep.steps[1].ok == true
			and rep.steps[2].ok == true
			and type(rep.steps[2].value) == "table"
			and rep.steps[2].value.echo == "pit-lane-42"
			and rep.steps[2].value.isServer == true
		check(
			"Phase 3: umbilical test --open runs Edit eval + Play Solo in connected Studio",
			openOk,
			testRes.stdout .. testRes.stderr
		)
	end

	-- 5. `umbilical mcp` talking to the real connected Studio
	do
		local mcpArgs = { "mcp", PROJECT, "--port", tostring(SERVER_PORT) }
		local mcpProc = if EXE
			then process.create(EXE, mcpArgs)
			else process.create("lune", { "run", "src/main.luau", table.unpack(mcpArgs) })
		mcpProc.stdin:write(serde.encode("json", {
			jsonrpc = "2.0",
			id = 1,
			method = "initialize",
			params = {
				protocolVersion = "2025-06-18",
				capabilities = {},
				clientInfo = { name = "studio-test", version = "1" },
			},
		}) .. "\n" .. serde.encode("json", {
			jsonrpc = "2.0",
			id = 2,
			method = "tools/call",
			params = {
				name = "umbilical_eval",
				arguments = { code = "return workspace.Gravity * 2" },
			},
		}) .. "\n")
		mcpProc.stdin:close()
		local mcpOut = mcpProc.stdout:readToEnd()
		local mcpStatus = mcpProc:status()
		local got100 = false
		for line in string.gmatch(mcpOut, "[^\r\n]+") do
			local okLine, msg = pcall(serde.decode, "json" :: "json", line)
			if okLine and type(msg) == "table" and msg.id == 2 and msg.result and msg.result.content then
				local payload = serde.decode("json", msg.result.content[1].text)
				if payload.value == 100 then
					got100 = true
				end
			end
		end
		check(
			"Phase 3: umbilical mcp evaluates Luau in real Studio and exits on EOF",
			mcpStatus.ok and got100,
			mcpOut
		)
	end

	-- 6. Audit checks: dynamic UmbilicalDisableSync toggle, PaneDivider layout, open-script interleave, and serverError clear on sync.
	do
		local function waitAuditReport(stepId: number, timeout: number): any?
			local s = os.clock()
			while harness.getReport(stepId) == nil and os.clock() - s < timeout and getStudioOut() == nil do
				task.wait(0.05)
			end
			return harness.getReport(stepId)
		end
		local stNow = serverStatus()
		local revNow = if stNow then stNow.revision else 1
		harness.setCurrent({
			ready = true,
			step = 99,
			action = "testDisableAttribute",
			expectedRevision = revNow,
		})
		local disRep = waitAuditReport(99, 20)
		local disOk = disRep ~= nil
			and disRep.disabledClientCount == 0
			and disRep.disabledStatus == "Sync off"
			and disRep.reconnected == true
			and disRep.reenabledTitle == "Fixture"
			and disRep.pinnedPortAfterWsReset == SERVER_PORT
		check(
			"Audit: UmbilicalDisableSync toggles dynamically and Workspace reset preserves UmbilicalPort",
			disOk,
			if disRep then serde.encode("json", disRep) else "no report"
		)

		harness.setCurrent({
			ready = true,
			step = 98,
			action = "testLayoutDivider",
		})
		local divRep = waitAuditReport(98, 15)
		check(
			"UI layout follows the panel size (StyleQuery): tiny hides the version, short hides the feed, wide puts it beside the details",
			divRep ~= nil
				and divRep.tinyVersionVisible == false
				and divRep.shortVisible == false
				and divRep.shortFeedVisible == false
				and divRep.wideVisible == true
				and divRep.wideSideBySide == true,
			if divRep then serde.encode("json", divRep) else "no report"
		)

		-- Open Util in ScriptEditorService so UpdateSourceAsync yields, then rapidly send patch + root-change sync.
		harness.setCurrent({
			ready = true,
			step = 97,
			action = "openScriptDoc",
		})
		local openRep = waitAuditReport(97, 15)
		check(
			"Audit: opened Util in ScriptEditorService for interleave check",
			openRep ~= nil and openRep.opened == true,
			if openRep then serde.encode("json", openRep) else "no report"
		)
		write("src/shared/Util.luau", "return 'interleave-step-1'\n")
		task.wait(0.05)
		write("src/shared/InterleaveNew.luau", "return 99\n")
		task.wait(0.05)
		local stBefore = serverStatus()
		local beforeWaitRev = if stBefore then stBefore.revision else 0
		local okWait, waitData = postJson(baseUrl .. "/sync/wait", { timeout = 15 })
		local treeOk, treeData = postJson(baseUrl .. "/tree", {
			path = "ReplicatedStorage.Shared.InterleaveNew",
			depth = 0,
		})
		local utilOk, utilData = postJson(baseUrl .. "/tree", {
			path = "ReplicatedStorage.Shared.Util",
			depth = 0,
		})
		local stInterleave = serverStatus()
		local interleaveClean = okWait
			and waitData.ok == true
			and treeOk
			and treeData.ok == true
			and utilOk
			and utilData.ok == true
			and string.find(
				tostring(utilData.tree.root.properties.Source or ""),
				"interleave-step-1",
				1,
				true
			) ~= nil
			and stInterleave ~= nil
			and #stInterleave.clients >= 1
			and stInterleave.clients[1].ackedRevision >= beforeWaitRev
			and #stInterleave.clients[1].errors == 0
		check(
			"Audit: queued sync/patch applies in order while ScriptEditorService yields",
			interleaveClean,
			serde.encode("json", { waitData = waitData, treeData = treeData, utilData = utilData })
		)

		-- Break default.project.json -> serverError banner shows; fix with root rename (triggers full sync) -> clears.
		local savedGoodProject = fs.readFile(PROJECT)
		fs.writeFile(PROJECT, "{ broken")
		harness.setCurrent({
			ready = true,
			step = 96,
			action = "readUiState",
			expectDiagVisible = true,
			waitText = "Project error",
		})
		local errBannerRep = waitAuditReport(96, 15)
		check(
			"Audit: broken project shows Project error banner and Sync Error status",
			errBannerRep ~= nil
				and errBannerRep.diagVisible == true
				and string.find(tostring(errBannerRep.diagText or ""), "Project error", 1, true) ~= nil
				and string.find(tostring(errBannerRep.statusText or ""), "Sync error", 1, true) ~= nil,
			if errBannerRep then serde.encode("json", errBannerRep) else "no report"
		)

		-- Rename root so serve sends a full `sync` (not a `patch`), verifying `sync` clears `serverError`.
		fs.writeFile(
			PROJECT,
			(string.gsub(savedGoodProject, '"name": "Fixture"', '"name": "FixtureCleared"'))
		)
		postJson(baseUrl .. "/sync/wait", { timeout = 15 })
		harness.setCurrent({
			ready = true,
			step = 95,
			action = "readUiState",
			expectDiagVisible = false,
			waitText = "",
		})
		local clearedBannerRep = waitAuditReport(95, 15)
		check(
			"Audit: full sync clears serverError banner and restores In Sync status",
			clearedBannerRep ~= nil
				and clearedBannerRep.diagVisible == false
				and string.find(tostring(clearedBannerRep.statusText or ""), "In sync", 1, true) ~= nil
				and string.find(tostring(clearedBannerRep.lastSyncText or ""), " ms", 1, true) ~= nil,
			if clearedBannerRep then serde.encode("json", clearedBannerRep) else "no report"
		)

		-- 6b. Feature 4a: Pause / Resume sync for this session.
		harness.setCurrent({
			ready = true,
			step = 94,
			action = "pauseSync",
		})
		local pauseRep = waitAuditReport(94, 15)
		check(
			"Feature 4a: Pause button pauses sync and shows Paused state",
			pauseRep ~= nil
				and pauseRep.pauseBtnText == "Resume"
				and string.find(tostring(pauseRep.statusText or ""), "Paused", 1, true) ~= nil,
			if pauseRep then serde.encode("json", pauseRep) else "no report"
		)

		local stPausedBefore = serverStatus()
		local revBeforePauseEdit = if stPausedBefore then stPausedBefore.revision else 0
		write("src/shared/Util.luau", "return 'while-paused-update'\n")
		local waitRev = os.clock()
		while os.clock() - waitRev < 10 do
			local stNow2 = serverStatus()
			if stNow2 and stNow2.revision > revBeforePauseEdit then
				break
			end
			task.wait(0.05)
		end
		task.wait(0.35)
		local stAfterPauseEdit = serverStatus()
		local targetResumeRev = if stAfterPauseEdit then stAfterPauseEdit.revision else revBeforePauseEdit + 1
		local clientAckedWhilePaused = if stAfterPauseEdit and #stAfterPauseEdit.clients >= 1
			then (stAfterPauseEdit.clients[1].ackedRevision or 0)
			else 0
		harness.setCurrent({
			ready = true,
			step = 93,
			action = "checkPausedAndResume",
			expectedRevision = targetResumeRev,
		})
		local resumeRep = waitAuditReport(93, 20)
		check(
			"Feature 4a: Paused defers patches (pending count) and Resume requests full sync",
			resumeRep ~= nil
				and clientAckedWhilePaused < targetResumeRev
				and string.find(tostring(resumeRep.sourceWhilePaused or ""), "while-paused-update", 1, true) == nil
				and string.find(tostring(resumeRep.statusWhilePaused or ""), "pending", 1, true) ~= nil
				and resumeRep.resumedAcked == true
				and string.find(tostring(resumeRep.sourceAfterResume or ""), "while-paused-update", 1, true) ~= nil
				and resumeRep.pauseBtnText == "Pause"
				and string.find(tostring(resumeRep.statusAfterResume or ""), "In sync", 1, true) ~= nil,
			if resumeRep then serde.encode("json", resumeRep) else "no report"
		)

		-- 6c. Feature 4b: Sync history (last 20 revisions, expandable touched paths).
		write("src/shared/HistoryTarget.luau", "return 'hist'\n")
		postJson(baseUrl .. "/sync/wait", { timeout = 15 })
		harness.setCurrent({
			ready = true,
			step = 92,
			action = "testHistory",
		})
		local histRep = waitAuditReport(92, 15)
		check(
			"Feature 4b: History tab lists recent revisions and expands to show touched instance paths",
			histRep ~= nil
				and histRep.histListVisible == true
				and (histRep.rowCount or 0) >= 1
				and (histRep.rowCount or 99) <= 20
				and histRep.pathsVisibleBefore == false
				and histRep.pathsVisibleAfter == true
				and string.find(tostring(histRep.pathsText or ""), "HistoryTarget", 1, true) ~= nil,
			if histRep then serde.encode("json", histRep) else "no report"
		)

		-- 6d. Feature 4c: Error details + click selects instance in Explorer (Selection:Set).
		write("src/shared/TooLong.luau", string.rep("--x\n", 50000))
		postJson(baseUrl .. "/sync/wait", { timeout = 15 })
		harness.setCurrent({
			ready = true,
			step = 91,
			action = "testErrorDetails",
		})
		local errDetRep = waitAuditReport(91, 15)
		check(
			"Feature 4c: Errors tab lists apply errors and clicking selects the instance in Explorer",
			errDetRep ~= nil
				and errDetRep.errListVisible == true
				and (errDetRep.errRowCount or 0) >= 1
				and string.find(tostring(errDetRep.errMsgText or ""), "TooLong", 1, true) ~= nil
				and string.find(tostring(errDetRep.selectedPath or ""), "TooLong", 1, true) ~= nil,
			if errDetRep then serde.encode("json", errDetRep) else "no report"
		)
		fs.removeFile(ROOT .. "/src/shared/TooLong.luau")
		postJson(baseUrl .. "/sync/wait", { timeout = 15 })

		-- 6e. Feature 4e: Disable sync toggle with confirmation, and re-enable.
		local stBeforeDisable = serverStatus()
		local revBeforeDisable = if stBeforeDisable then stBeforeDisable.revision else 1
		harness.setCurrent({
			ready = true,
			step = 90,
			action = "testDisableToggle",
			expectedRevision = revBeforeDisable,
		})
		local disTogRep = waitAuditReport(90, 20)
		check(
			"Feature 4e: Disable Sync requires confirmation, sets UmbilicalDisableSync, and re-enables cleanly",
			disTogRep ~= nil
				and disTogRep.confirmVisible == true
				and disTogRep.attrBeforeConfirm == nil
				and disTogRep.attrAfterConfirm == true
				and disTogRep.disabledClientCount == 0
				and disTogRep.btnTextWhileDisabled == "Enable sync"
				and disTogRep.reconnected == true
				and disTogRep.attrAfterEnable == nil
				and disTogRep.btnTextAfterEnable == "Disable sync",
			if disTogRep then serde.encode("json", disTogRep) else "no report"
		)
	end

	-- 7. Port bug checks: pinned lock, connected switch A -> B (assert A loses client, B gets it), then pending switch B -> A.
	do
		local SECOND_PORT = SERVER_PORT + 4
		local SECOND_WORK = WORK .. "/second"
		local SECOND_PROJECT = SECOND_WORK .. "/default.project.json"
		if not serverStatusAt(SECOND_PORT) then
			fs.copy("tests/fixtures/full", SECOND_WORK)
			fs.writeFile(SECOND_WORK .. "/src/shared/Util.luau", "return { fromSecondServer = true }\n")
			fs.writeFile(SECOND_WORK .. "/src/shared/SecondOnly.luau", 'return "second"\n')
			local secondServer = startServerOn(
				SECOND_PORT,
				{ "serve", SECOND_PROJECT, "--port", tostring(SECOND_PORT), "--no-sourcemap" },
				serverLog
			)
			local function waitReport(stepId: number, timeout: number): any?
				local s = os.clock()
				while
					harness.getReport(stepId) == nil
					and os.clock() - s < timeout
					and getStudioOut() == nil
				do
					task.wait(0.05)
				end
				return harness.getReport(stepId)
			end

			harness.setCurrent({
				ready = true,
				step = 100,
				action = "checkPinnedPort",
				tryPort = SECOND_PORT,
			})
			local pinRep = waitReport(100, 15)
			local pinOk = pinRep ~= nil
				and pinRep.hasWidget == true
				and pinRep.initialText == tostring(SERVER_PORT)
				and pinRep.initialEditable == false
				and pinRep.pinHintVisible == true
				and string.find(tostring(pinRep.pinHintText or ""), "UmbilicalPort", 1, true) ~= nil
				and pinRep.unpinVisible == true
				and pinRep.afterEditText == tostring(SERVER_PORT)
			check(
				"Port UI shows current port, explains Workspace.UmbilicalPort pin, and blocks edits while pinned",
				pinOk,
				if pinRep then serde.encode("json", pinRep) else "no report"
			)

			-- Switch while CONNECTED to server A (SERVER_PORT stays running!): assert B gets client and A loses it.
			local secondStatus = serverStatusAt(SECOND_PORT)
			local secondRev = if secondStatus then secondStatus.revision else 1
			local secondDisk = snapshotLib.fromProject(SECOND_PROJECT)
			local secondRefs = tree.refTargets(secondDisk)
			harness.setCurrent({
				ready = true,
				step = 101,
				action = "portSwitch",
				oldPort = SERVER_PORT,
				newPort = SECOND_PORT,
				expectedRevision = secondRev,
				expected = skeleton(secondDisk, secondRefs),
			})
			local switchRep = waitReport(101, 20)
			local switchDiffs = if switchRep and switchRep.tree
				then compareSnapshot(switchRep.tree, SECOND_PROJECT, "game")
				else { "no tree report" }
			local switchOk = switchRep ~= nil
				and switchRep.unpinnedEditable == true
				and switchRep.unpinnedHintVisible == false
				and switchRep.unpinnedBtnVisible == false
				and switchRep.acked == true
				and switchRep.oldClientCount == 0
				and switchRep.finalText == tostring(SECOND_PORT)
				and #switchDiffs == 0
				and (switchRep.seconds or 99) < 4
			check(
				string.format(
					"Port change while connected disconnects from server A and syncs from server B (%.0f ms)",
					((if switchRep then switchRep.seconds else 0) or 0) * 1000
				),
				switchOk,
				if switchRep
					then serde.encode("json", {
						acked = switchRep.acked,
						oldClientCount = switchRep.oldClientCount,
						seconds = switchRep.seconds,
						finalText = switchRep.finalText,
						diffs = switchDiffs,
					})
					else "no report"
			)

			-- Now stop server B so the plugin is in a pending reconnect state on SECOND_PORT, then switch back to SERVER_PORT.
			stopServerOn(secondServer, SECOND_PORT)
			task.wait(0.25)
			write("src/shared/PendingBack.luau", 'return "back-from-pending"\n')
			task.wait(0.2)
			local backStatus = serverStatusAt(SERVER_PORT)
			local backRev = if backStatus then backStatus.revision else 1
			local backDisk = snapshotLib.fromProject(PROJECT)
			local backRefs = tree.refTargets(backDisk)
			harness.setCurrent({
				ready = true,
				step = 102,
				action = "portSwitch",
				newPort = SERVER_PORT,
				expectedRevision = backRev,
				expected = skeleton(backDisk, backRefs),
			})
			local backRep = waitReport(102, 20)
			local backDiffs = if backRep and backRep.tree
				then compareSnapshot(backRep.tree, PROJECT, "game")
				else { "no tree report" }
			check(
				string.format(
					"Port change while pending abandons attempt immediately and syncs from server A (%.0f ms)",
					((if backRep then backRep.seconds else 0) or 0) * 1000
				),
				backRep ~= nil
					and backRep.acked == true
					and backRep.finalText == tostring(SERVER_PORT)
					and #backDiffs == 0
					and (backRep.seconds or 99) < 4,
				if backRep
					then serde.encode("json", {
						acked = backRep.acked,
						seconds = backRep.seconds,
						finalText = backRep.finalText,
						diffs = backDiffs,
					})
					else "no report"
			)
		else
			check("second test port available", false, `port {SECOND_PORT} busy`)
		end
	end
end

local function finishStudio(sessionHarness: Harness, outFn: () -> string?): string?
	sessionHarness.setCurrent({ done = true })
	local closing = os.clock()
	while outFn() == nil and os.clock() - closing < 60 do
		task.wait(0.1)
	end
	return outFn()
end

local function closeStudioSession(
	sessionName: string,
	sessionHarness: Harness,
	outFn: () -> string?,
	serverProc: process.ChildProcess,
	port: number
)
	local out = finishStudio(sessionHarness, outFn)
	check(`{sessionName} closed`, out ~= nil, "still running after 60 s")
	print(`{sessionName}: ` .. (string.match(out or "", "STUDIO [^\r\n]*") or tostring(out)))

	local status = serverStatusAt(port)
	for _, client in (if status then status.clients else {}) do
		check(
			`{sessionName} client {client.client} reported no apply errors`,
			#client.errors == 0,
			table.concat(client.errors, "; ")
		)
	end

	stopServerOn(serverProc, port)
	sessionHarness.stop()
end

closeStudioSession("Studio", harness, getStudioOut, server, SERVER_PORT)

-- Phase 3: standalone `umbilical test --hidden` (fresh hidden Studio, Edit eval + Play Solo).
if FIXTURE then
	local hiddenRes = run({
		"test",
		PROJECT,
		"--hidden",
		"--eval",
		"return { ok = true, gravity = workspace.Gravity }",
		"--playtest",
		'{"umbilicalTest":true,"token":"hidden-run-99"}',
		"--json",
	})
	local okDec, rep = pcall(serde.decode, "json" :: "json", hiddenRes.stdout)
	local hiddenOk = hiddenRes.ok
		and okDec
		and rep.ok == true
		and rep.mode == "hidden"
		and #rep.steps == 2
		and rep.steps[1].ok == true
		and type(rep.steps[1].value) == "table"
		and rep.steps[1].value.gravity == 50
		and rep.steps[2].ok == true
		and type(rep.steps[2].value) == "table"
		and rep.steps[2].value.echo == "hidden-run-99"
	check(
		"Phase 3: umbilical test --hidden runs Edit eval + Play Solo in isolated hidden Studio",
		hiddenOk,
		hiddenRes.stdout .. hiddenRes.stderr
	)
end

-- Model project session: serve a non-DataModel project on a pinned port and verify ServerStorage mounting + patch.
local modelLogPath = WORK .. "/model-session/studio-output.log"
if FIXTURE then
	local MODEL_PORT = SERVER_PORT + 2
	local MODEL_HARNESS_PORT = SERVER_PORT + 3
	local MODEL_WORK = WORK .. "/model-session"
	local MODEL_ROOT = MODEL_WORK .. "/full"
	local MODEL_PROJECT = MODEL_ROOT .. "/model.project.json"
	local MODEL_PLACE = MODEL_WORK .. "/ModelTest.rbxl"

	if serverStatusAt(MODEL_PORT) then
		print(`FAIL port {MODEL_PORT} is busy: stop that umbilical serve first`)
		exitTest(1)
	end

	fs.writeDir(MODEL_WORK)
	fs.copy("tests/fixtures/full", MODEL_ROOT)
	local modelPlaceRoot = snapshotLib.fromProject(MODEL_ROOT .. "/default.project.json")
	local modelGame = roblox.deserializePlace(dom.serialize(modelPlaceRoot, "rbxl"))
	local modelWs = (modelGame :: any):GetService("Workspace")
	modelWs:SetAttribute("UmbilicalPort", MODEL_PORT)
	fs.writeFile(MODEL_PLACE, roblox.serializePlace(modelGame))

	local modelServer = startServerOn(
		MODEL_PORT,
		{ "serve", MODEL_PROJECT, "--port", tostring(MODEL_PORT), "--no-sourcemap" },
		serverLog
	)
	local modelHarness = startHarness(MODEL_HARNESS_PORT)
	local modelStarted = os.clock()
	local getModelStudioOut = launchStudio(MODEL_WORK, MODEL_PLACE, MODEL_HARNESS_PORT, MODEL_PORT)

	local modelSteps: { Step } = {
		{ name = "model project mounts under ServerStorage with expected subtree" },
		{
			name = "model project patches script edit below ServerStorage",
			mutate = function()
				fs.writeFile(MODEL_ROOT .. "/src/shared/Util.luau", "return { modelEdited = true }\n")
			end,
		},
		{
			name = "model project patches added script below ServerStorage",
			mutate = function()
				fs.writeFile(MODEL_ROOT .. "/src/shared/ModelAdded.luau", "return 123\n")
			end,
		},
	}

	runStepList(
		modelSteps,
		MODEL_PROJECT,
		MODEL_PORT,
		"ServerStorage",
		modelHarness,
		getModelStudioOut,
		modelStarted
	)
	closeStudioSession("Model Studio", modelHarness, getModelStudioOut, modelServer, MODEL_PORT)
end

local function testPublishedPlace()
	local port = SERVER_PORT + 4
	local harnessPort = port + 1
	if serverStatusAt(port) then
		check("published-place test port available", false, `port {port} busy`)
		return
	end
	local work = WORK .. "/published-session"
	local original = work .. "/original"
	local copied = work .. "/copy"
	local place = work .. "/PublishedTest.rbxl"
	local projectName = "/default.project.json"
	local placeProject = work .. "/place.project.json"
	local placeId = os.time()
	fs.writeDir(original)
	fs.writeFile(
		placeProject,
		serde.encode("json", {
			name = "Published pairing fixture",
			tree = {
				["$className"] = "DataModel",
				Workspace = { ["$attributes"] = { UmbilicalPort = port, UmbilicalTestPlaceId = placeId } },
			},
		})
	)
	fs.writeFile(place, dom.serialize(snapshotLib.fromProject(placeProject), "rbxl"))
	fs.writeFile(
		original .. projectName,
		serde.encode("json", {
			name = "Published pairing fixture",
			tree = {
				["$className"] = "DataModel",
				ReplicatedStorage = { PublishedPairingMarker = { ["$path"] = "PublishedPairingMarker.luau" } },
			},
		})
	)
	fs.writeFile(original .. "/PublishedPairingMarker.luau", "return true\n")
	fs.copy(original, copied)

	local pairingHarness = startHarness(harnessPort)
	local function serve(folder: string): process.ChildProcess
		return startServerOn(
			port,
			{ "serve", folder .. projectName, "--port", tostring(port), "--no-sourcemap" },
			serverLog
		)
	end
	local function launch(name: string): () -> string?
		local dir = work .. "/" .. name
		fs.writeDir(dir)
		pairingHarness.setCurrent({ ready = false })
		return launchStudio(dir, place, harnessPort, port)
	end
	local function readStep(id: number, mode: string, outFn: () -> string?, timeout: number): any
		pairingHarness.setCurrent({ ready = true, step = id, action = "publishedPlace", mode = mode })
		local start = os.clock()
		while pairingHarness.getReport(id) == nil and outFn() == nil and os.clock() - start < timeout do
			task.wait(0.05)
		end
		return pairingHarness.getReport(id) or { error = outFn() or "no report from Studio" }
	end
	local function close(name: string, outFn: () -> string?)
		local out = finishStudio(pairingHarness, outFn)
		check(`{name} closed cleanly`, out ~= nil and string.find(out, "exit=0", 1, true) ~= nil, out)
	end
	local function confirmPrompt(name: string, report: any, messagePrefix: string): boolean
		local ok = report.calloutVisible == true
			and report.once == "Sync once"
			and report.always == "Always for this place"
			and string.sub(report.message, 1, #messagePrefix) == messagePrefix
			and string.find(report.message, `PlaceId {placeId}`, 1, true) ~= nil
			and report.clientCount == 0
			and report.markerPresent == false
		check(`{name} asks before starting (zero clients, marker absent)`, ok, serde.encode("json", report))
		return ok
	end

	local firstServer = serve(original)
	local firstId = (serverStatusAt(port) or {}).projectId
	local first = launch("consent")
	local initial = readStep(1, "prompt", first, 240)
	if confirmPrompt("Published place", initial, "Sync ") then
		local accepted = readStep(2, "remember", first, 25)
		check(
			`Always for this place: {accepted.clicks or 0} click, ack {accepted.ackedRevision or 0}, Forget visible={tostring(
				accepted.forgetVisible
			)}`,
			accepted.clicks == 1
				and (accepted.ackedRevision or 0) > 0
				and accepted.markerPresent
				and accepted.forgetVisible,
			serde.encode("json", accepted)
		)
	end
	close("First published Studio", first)

	local reopenedAt = os.clock()
	local reopened = launch("reopen")
	local resumed = readStep(3, "resume", reopened, 240)
	check(
		string.format(
			"Reopened published place after %.2f s: %d clicks, ack %d",
			os.clock() - reopenedAt,
			resumed.clicks or 0,
			resumed.ackedRevision or 0
		),
		resumed.clicks == 0
			and (resumed.ackedRevision or 0) > 0
			and resumed.markerPresent
			and not resumed.calloutVisible
			and not resumed.prompted,
		serde.encode("json", resumed)
	)
	close("Reopened published Studio", reopened)
	stopServerOn(firstServer, port)

	local copyServer = serve(copied)
	local copyId = (serverStatusAt(port) or {}).projectId
	check(
		"copied checkout has another projectId on the same port",
		type(firstId) == "string" and type(copyId) == "string" and firstId ~= copyId
	)
	local switched = launch("copy-checkout")
	local different = readStep(4, "prompt", switched, 240)
	confirmPrompt("Another project or checkout", different, "Another project or checkout")
	-- Forget from the copied checkout, then reconnect to verify the binding was removed from the test settings.
	local forgotten = readStep(5, "forget", switched, 25)
	confirmPrompt("After Forget place and reconnect", forgotten, "Sync ")
	check(
		"Forget place removes the test binding",
		forgotten.forgetVisible == false and forgotten.clicks == 2,
		serde.encode("json", forgotten)
	)
	close("Copied checkout Studio", switched)
	stopServerOn(copyServer, port)
	pairingHarness.stop()
end

if FIXTURE then
	testPublishedPlace()
end

for _, logPath in { WORK .. "/studio-output.log", modelLogPath } do
	if fs.isFile(logPath) then
		for line in string.gmatch(fs.readFile(logPath), "[^\r\n]+") do
			if string.find(line, "[Umbilical]", 1, true) then
				print("  studio: " .. line)
			end
		end
	end
end
if failures > 0 then
	print("--- server log")
	for _, line in serverLog do
		print("  " .. line)
	end
	print(`STUDIO FAILED: {failures} check(s)`)
	exitTest(1)
end
print("STUDIO OK")
exitTest(0)
