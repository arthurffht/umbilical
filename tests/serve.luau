--!strict
-- End-to-end test of `umbilical serve` without Studio. A Lune client speaks the protocol, keeps a mirror of the
-- tree by applying the sync and every patch (what the Studio plugin does), and after each change on disk the mirror
-- must equal a fresh snapshot of the files.
--
--   lune run tests/serve.luau [--exe <umbilical.exe>]

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local pathLib = require("../src/lib/path")
local snapshotLib = require("../src/lib/snapshot")
local tree = require("../src/lib/tree")
local sourcemapLib = require("../src/lib/sourcemap")
local values = require("../src/lib/values")
local vfsLib = require("../src/lib/vfs")
local wire = require("../src/lib/wire")

type Snapshot = snapshotLib.Snapshot

local exeIndex = table.find(process.args, "--exe")
local EXE = if exeIndex then process.args[exeIndex + 1] else nil
local WORK = pathLib.absolute("build/serve-test")
local ROOT = WORK .. "/full"
local PROJECT = ROOT .. "/default.project.json"

-- Pick a free port seeded from time and checkout path so parallel runs in separate worktrees never collide.
local function pickFreePort(): number
	local seed = os.time() * 997 + math.floor((os.clock() % 1000) * 1000)
	for i = 1, #WORK do
		seed = (seed * 31 + string.byte(WORK, i)) % 1000003
	end
	local base = 36000 + (seed % 10000)
	for offset = 0, 200 do
		local port = base + offset
		local ok, handle = pcall(net.serve, port, {
			address = "http://127.0.0.1",
			handleRequest = function()
				return "probe"
			end,
		})
		if ok then
			handle:stop()
			return port
		end
	end
	error("could not find a free port for tests/serve.luau")
end

local PORT = pickFreePort()

local failures = 0
local function check(name: string, ok: boolean, detail: string?)
	print(`{if ok then "ok  " else "FAIL"} {name}{if detail and not ok then ": " .. detail else ""}`)
	if not ok then
		failures += 1
	end
end

-- Fresh copy of the fixture to mutate.
if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
fs.writeDir(WORK)
fs.copy("tests/fixtures/full", ROOT)

local serverArgs = { "serve", PROJECT, "--port", tostring(PORT) }
local server = if EXE
	then process.create(EXE, serverArgs)
	else process.create("lune", { "run", "src/main.luau", table.unpack(serverArgs) })
local serverLog: { string } = {}
local function drainStream(stream: typeof(server.stdout), prefix: string)
	task.spawn(function()
		while true do
			local chunk = stream:read()
			if chunk == nil or chunk == "" then
				break
			end
			for line in string.gmatch(chunk, "[^\n]+") do
				table.insert(serverLog, prefix .. line)
			end
		end
	end)
end
drainStream(server.stdout, "")
drainStream(server.stderr, "[stderr] ")

-- POST /stop, then wait for the port to close. Killing `server` alone would only stop a Rokit shim.
local function stopServer(): boolean
	local request: net.FetchParams = { url = `http://127.0.0.1:{PORT}/stop`, method = "POST" }
	pcall(net.request, request)
	local started = os.clock()
	while os.clock() - started < 3 do
		local ok = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
		if not ok then
			server:kill()
			return true
		end
		task.wait(0.05)
	end
	server:kill()
	return false
end

local function finish(code: number): never
	stopServer()
	print("--- server log")
	for _, line in serverLog do
		print("  " .. line)
	end
	return process.exit(code)
end

local function status(): any?
	local ok, response = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
	if ok and response.ok then
		return serde.decode("json", response.body)
	end
	return nil
end

local function waitForStatus(predicate: (any) -> boolean, timeout: number): any?
	local started = os.clock()
	local last: any? = nil
	while true do
		last = status()
		if last and predicate(last) then
			return last
		end
		if os.clock() - started >= timeout then
			return last
		end
		task.wait(0.02)
	end
end

local expectedProjectLower = string.lower(PROJECT)
local startedServer = os.clock()
while true do
	local st = status()
	if st and type(st.projectFile) == "string" and string.lower(st.projectFile) == expectedProjectLower then
		break
	end
	if os.clock() - startedServer > 20 then
		print("FAIL server did not start")
		finish(1)
	end
	task.wait(0.05)
end
check(string.format("server answers /status after %.0f ms", (os.clock() - startedServer) * 1000), true)

-- The mirror: what Studio would hold.
type Mirror = {
	id: string,
	name: string,
	className: string,
	properties: { [string]: any },
	children: { Mirror },
	parent: Mirror?,
}

type Client = {
	socket: net.WebSocket,
	queue: { any },
	byId: { [string]: Mirror },
	root: Mirror?,
	mount: string?,
	revision: number,
}

type PendingRef = {
	node: Mirror,
	name: string,
	targetId: string,
}

local function recordProperty(node: Mirror, name: string, encoded: any, pendingRefs: { PendingRef })
	if type(encoded) == "table" then
		local kind, v = next(encoded)
		if kind == nil then
			node.properties[name] = nil
			return
		elseif kind == "Ref" then
			if type(v) == "string" then
				table.insert(pendingRefs, { node = node, name = name, targetId = v })
			else
				node.properties[name] = nil
			end
			return
		end
	end
	node.properties[name] = wire.decode(encoded)
end

local function applyPendingRefs(client: Client, pendingRefs: { PendingRef })
	for _, entry in pendingRefs do
		entry.node.properties[entry.name] =
			assert(client.byId[entry.targetId], "Ref points to unknown id " .. entry.targetId)
	end
end

local function decodeNode(client: Client, encoded: any, parent: Mirror?, pendingRefs: { PendingRef }): Mirror
	local node: Mirror = {
		id = encoded.id,
		name = encoded.name,
		className = encoded.className,
		properties = {},
		children = {},
		parent = parent,
	}
	for name, value in encoded.properties do
		recordProperty(node, name, value, pendingRefs)
	end
	client.byId[node.id] = node
	for _, child in encoded.children do
		table.insert(node.children, decodeNode(client, child, node, pendingRefs))
	end
	return node
end

local function forget(client: Client, node: Mirror)
	client.byId[node.id] = nil
	for _, child in node.children do
		forget(client, child)
	end
end

local function apply(client: Client, message: any)
	if message.type == "welcome" then
		client.mount = message.mount
	elseif message.type == "sync" then
		client.byId = {}
		local pendingRefs: { PendingRef } = {}
		if client.mount == "ServerStorage" then
			local gameRoot: Mirror = {
				id = "__game__",
				name = "game",
				className = "DataModel",
				properties = {},
				children = {},
				parent = nil,
			}
			local serverStorage: Mirror = {
				id = "__ServerStorage__",
				name = "ServerStorage",
				className = "ServerStorage",
				properties = {},
				children = {},
				parent = gameRoot,
			}
			table.insert(gameRoot.children, serverStorage)
			table.insert(serverStorage.children, decodeNode(client, message.root, serverStorage, pendingRefs))
			client.root = gameRoot
		else
			client.root = decodeNode(client, message.root, nil, pendingRefs)
		end
		applyPendingRefs(client, pendingRefs)
	elseif message.type == "patch" then
		local pendingRefs: { PendingRef } = {}
		for _, id in message.removed do
			local node = assert(client.byId[id], "removed an unknown id " .. id)
			local parent = assert(node.parent)
			table.remove(parent.children, assert(table.find(parent.children, node)))
			forget(client, node)
		end
		for _, addition in message.added do
			local parent = assert(client.byId[addition.parentId], "added under an unknown id")
			table.insert(parent.children, decodeNode(client, addition.node, parent, pendingRefs))
		end
		for _, update in message.updated do
			local node = assert(client.byId[update.id], "updated an unknown id " .. update.id)
			for name, value in update.changed do
				recordProperty(node, name, value, pendingRefs)
			end
			for _, name in update.reset do
				node.properties[name] = nil
			end
		end
		applyPendingRefs(client, pendingRefs)
	end
	if message.revision then
		client.revision = message.revision
		client.socket:send(serde.encode("json", { type = "ack", revision = message.revision, errors = {} }))
	end
end

local function connect(targetPort: number?): Client
	local socket = net.socket(`ws://127.0.0.1:{targetPort or PORT}`)
	local client: Client = { socket = socket, queue = {}, byId = {}, root = nil, mount = nil, revision = 0 }
	socket:send(serde.encode("json", {
		type = "hello",
		protocol = 1,
		client = "tests/serve.luau",
		placeId = 0,
		placeName = "test",
		capabilities = { "logs", "rpc" },
	}))
	task.spawn(function()
		while true do
			local raw = socket:next()
			if raw == nil then
				break
			end
			local message = serde.decode("json", raw)
			apply(client, message)
			table.insert(client.queue, { message = message, at = os.clock() })
		end
	end)
	return client
end

-- Waits for a message of `kind`; returns it and when it arrived.
local function waitFor(client: Client, kind: string, timeout: number): (any?, number)
	local started = os.clock()
	while true do
		for i, entry in client.queue do
			if entry.message.type == kind then
				table.remove(client.queue, i)
				return entry.message, entry.at
			end
		end
		if os.clock() - started >= timeout then
			return nil, 0
		end
		task.wait(0.005)
	end
end

local function sortedChildren(children: { any }): { any }
	local list = table.clone(children)
	table.sort(list, function(a, b)
		return a.name .. "\0" .. a.className < b.name .. "\0" .. b.className
	end)
	return list
end

type RefCheck = {
	mirror: Mirror,
	prop: string,
	target: Snapshot,
	where: string,
}

-- Differences between the mirror and a snapshot of the files.
local function compare(
	mirror: Mirror,
	node: Snapshot,
	where: string,
	out: { string },
	refs: { [Snapshot]: { [string]: Snapshot } },
	mirrorBySnap: { [Snapshot]: Mirror },
	refChecks: { RefCheck }
)
	mirrorBySnap[node] = mirror
	if mirror.className ~= node.className then
		table.insert(out, `{where}: class {mirror.className} ~= {node.className}`)
		return
	end
	local props = tree.properties(node)
	for name, value in props do
		-- Not sent: a plugin cannot set it (the place file carries it).
		if not values.isScriptable(node.className, name) then
			continue
		end
		if not wire.equal(mirror.properties[name], value) then
			table.insert(out, `{where}.{name} differs`)
		end
	end
	local nodeRefs = refs[node]
	if nodeRefs then
		for propName, targetSnap in nodeRefs do
			if values.isScriptable(node.className, propName) then
				table.insert(refChecks, {
					mirror = mirror,
					prop = propName,
					target = targetSnap,
					where = where,
				})
			end
		end
	end
	for name in mirror.properties do
		local isExpectedRef = nodeRefs ~= nil
			and nodeRefs[name] ~= nil
			and values.isScriptable(node.className, name)
		if props[name] == nil and not isExpectedRef then
			table.insert(out, `{where}.{name} should not be set`)
		end
	end
	local a = sortedChildren(mirror.children)
	local b = sortedChildren(node.children)
	if #a ~= #b then
		table.insert(out, `{where}: {#a} children ~= {#b}`)
		return
	end
	for i = 1, #a do
		if a[i].name ~= b[i].name then
			table.insert(out, `{where}: child {a[i].name} ~= {b[i].name}`)
		else
			compare(a[i], b[i], `{where}.{a[i].name}`, out, refs, mirrorBySnap, refChecks)
		end
	end
end

local function mountedMirror(client: Client, disk: Snapshot): (Mirror?, string)
	local root = assert(client.root)
	if client.mount == "ServerStorage" then
		for _, svc in root.children do
			if svc.name == "ServerStorage" then
				for _, child in svc.children do
					if child.name == disk.name then
						return child, "ServerStorage." .. disk.name
					end
				end
			end
		end
		return nil, "ServerStorage." .. disk.name
	end
	return root, "game"
end

local function inSync(client: Client, projectFile: string?): (boolean, string?)
	local files = vfsLib.new()
	local disk = snapshotLib.fromProject(projectFile or PROJECT, files)
	local target, label = mountedMirror(client, disk)
	if not target then
		return false, `missing {label} in mirror`
	end
	local diffs: { string } = {}
	local refs = tree.refTargets(disk)
	local mirrorBySnap: { [Snapshot]: Mirror } = {}
	local refChecks: { RefCheck } = {}
	compare(target, disk, label, diffs, refs, mirrorBySnap, refChecks)
	for _, checkItem in refChecks do
		local expected = mirrorBySnap[checkItem.target]
		local actual = checkItem.mirror.properties[checkItem.prop]
		if actual ~= expected then
			table.insert(
				diffs,
				`{checkItem.where}.{checkItem.prop}: Ref {if actual then actual.name else "nil"} ~= {if expected
					then expected.name
					else "nil"}`
			)
		end
	end
	return #diffs == 0, table.concat(diffs, "; ", 1, math.min(#diffs, 5))
end

local function expectedSourcemap(projectFile: string): string
	local files = vfsLib.new()
	local disk, proj = snapshotLib.fromProject(projectFile, files)
	return sourcemapLib.encode(disk, proj.folder, { includeNonScripts = true, absolute = false }, files)
end

local client = connect()
local welcome = waitFor(client, "welcome", 5)
check("welcome", welcome ~= nil and welcome.protocol == 1 and welcome.mount == "game")
local sync = waitFor(client, "sync", 5)
check("full sync on connect", sync ~= nil)
local okSync, syncDiff = inSync(client)
check(
	`mirror equals the files after the sync ({snapshotLib.count((snapshotLib.fromProject(PROJECT)))} instances)`,
	okSync,
	syncDiff
)
check(
	"serve writes sourcemap.json in the project folder at start",
	fs.isFile(ROOT .. "/sourcemap.json")
		and fs.readFile(ROOT .. "/sourcemap.json") == expectedSourcemap(PROJECT)
)

local latencies: { number } = {}

-- Applies `mutate`, waits for the patch and checks the mirror. `expect` is a predicate on the patch.
local function scenario(name: string, mutate: () -> (), expect: ((any) -> boolean)?)
	local before = os.clock()
	mutate()
	local patch, at = waitFor(client, "patch", 5)
	if not patch then
		check(name, false, "no patch within 5 s")
		return
	end
	-- Later events of the same change may come as a second patch: give them a moment.
	task.wait(0.4)
	while waitFor(client, "patch", 0) do
	end
	local latency = (at - before) * 1000
	table.insert(latencies, latency)
	local ok, diff = inSync(client)
	local expected = expect == nil or expect(patch)
	check(
		string.format("%s (patch after %.0f ms)", name, latency),
		ok and expected,
		if not ok then diff else "unexpected patch: " .. serde.encode("json", patch)
	)
end

local function noPatch(name: string, mutate: () -> ())
	mutate()
	local patch = waitFor(client, "patch", 0.6)
	check(name, patch == nil, if patch then "got " .. serde.encode("json", patch) else nil)
end

local function write(file: string, contents: string)
	local full = ROOT .. "/" .. file
	local parent = pathLib.parent(full)
	if not fs.isDir(parent) then
		fs.writeDir(parent)
	end
	fs.writeFile(full, contents)
end

scenario("edit a script", function()
	write("src/shared/Util.luau", 'return { name = "Util", edited = true }\n')
end, function(patch)
	return #patch.updated == 1 and #patch.added == 0 and #patch.removed == 0
end)

scenario("add a script", function()
	write("src/shared/New.luau", "return 1\n")
end, function(patch)
	return #patch.added == 1
end)
check(
	"serve updates sourcemap.json when a script is added",
	fs.isFile(ROOT .. "/sourcemap.json")
		and fs.readFile(ROOT .. "/sourcemap.json") == expectedSourcemap(PROJECT)
)

scenario("add a folder with scripts", function()
	write("src/shared/Pack/A.luau", "return 'a'\n")
	write("src/shared/Pack/B.server.luau", "print('b')\n")
end)

scenario("delete a folder", function()
	fs.removeDir(ROOT .. "/src/shared/Pack")
end, function(patch)
	return #patch.removed >= 1
end)

scenario("rename a script", function()
	fs.move(ROOT .. "/src/shared/New.luau", ROOT .. "/src/shared/Renamed.luau")
end)

scenario("edit a meta file (attributes)", function()
	write("src/shared/Mod.meta.json", '{ "attributes": { "Version": 3, "Stable": false, "Added": "yes" } }\n')
end)

local function buildSampleModel(anchored: boolean, transparency: number, label: string): roblox.Instance
	local R = roblox :: any
	local root = roblox.Instance.new("Model") :: any
	root.Name = "IgnoredModelName"
	local part = roblox.Instance.new("Part") :: any
	part.Name = "Body"
	part.Anchored = anchored
	part.Transparency = transparency
	part.Size = R.Vector3.new(5, 2, 3)
	part:SetAttribute("Power", 9000)
	part:AddTag("ModelTag")
	part.Parent = root
	root.PrimaryPart = part
	local val = roblox.Instance.new("StringValue") :: any
	val.Name = "Caption"
	val.Value = label
	val.Parent = part
	return root
end

local function findMirrorChild(parent: Mirror?, name: string): Mirror?
	if not parent then
		return nil
	end
	for _, child in parent.children do
		if child.name == name then
			return child
		end
	end
	return nil
end

scenario("add a model file (.rbxmx) with properties", function()
	write(
		"src/shared/PropModel.rbxmx",
		roblox.serializeModel({ buildSampleModel(true, 0.25, "hello") }, true)
	)
end, function(patch)
	return #patch.added == 1
end)
do
	local rs = findMirrorChild(client.root, "ReplicatedStorage")
	local shared = findMirrorChild(rs, "Shared")
	local propModel = findMirrorChild(shared, "PropModel")
	local body = findMirrorChild(propModel, "Body")
	local caption = findMirrorChild(body, "Caption")
	check(
		"model file reaches client with properties, attributes, tags, internal refs and descendants",
		propModel ~= nil
			and body ~= nil
			and propModel.properties.PrimaryPart == body
			and body.properties.Anchored == true
			and body.properties.Transparency == 0.25
			and body.properties.Attributes ~= nil
			and body.properties.Attributes.Power == 9000
			and body.properties.Tags ~= nil
			and body.properties.Tags[1] == "ModelTag"
			and caption ~= nil
			and caption.properties.Value == "hello"
	)
end

scenario("add Rojo_Target_* forward refs (targets arrive in same patch)", function()
	write(
		"src/shared/ARefPointer.model.json",
		'{ "className": "Model", "attributes": { "Rojo_Target_PrimaryPart": "serve-target-part" }, "children": [ { "name": "Ptr", "className": "ObjectValue", "attributes": { "Rojo_Target_Value": "serve-target-script" } } ] }\n'
	)
	write("src/shared/ZTargetPart.model.json", '{ "id": "serve-target-part", "className": "Part" }\n')
	write("src/shared/ZTargetScript.luau", "return true\n")
	write("src/shared/ZTargetScript.meta.json", '{ "id": "serve-target-script" }\n')
end)
do
	local rs = findMirrorChild(client.root, "ReplicatedStorage")
	local shared = findMirrorChild(rs, "Shared")
	local pointer = findMirrorChild(shared, "ARefPointer")
	local ptrChild = findMirrorChild(pointer, "Ptr")
	local targetPart = findMirrorChild(shared, "ZTargetPart")
	local targetScript = findMirrorChild(shared, "ZTargetScript")
	check(
		"forward Rojo_Target_* refs resolve to exact mirror nodes",
		pointer ~= nil
			and targetPart ~= nil
			and targetScript ~= nil
			and ptrChild ~= nil
			and pointer.properties.PrimaryPart == targetPart
			and ptrChild.properties.Value == targetScript
	)
end

scenario("update existing node Rojo_Target_* to a newly added target in same patch", function()
	write("src/shared/NewTarget.model.json", '{ "id": "serve-new-target", "className": "Part" }\n')
	write(
		"src/shared/ARefPointer.model.json",
		'{ "className": "Model", "attributes": { "Rojo_Target_PrimaryPart": "serve-new-target" }, "children": [ { "name": "Ptr", "className": "ObjectValue", "attributes": { "Rojo_Target_Value": "serve-target-script" } } ] }\n'
	)
end)
do
	local rs = findMirrorChild(client.root, "ReplicatedStorage")
	local shared = findMirrorChild(rs, "Shared")
	local pointer = findMirrorChild(shared, "ARefPointer")
	local newTarget = findMirrorChild(shared, "NewTarget")
	check(
		"updated node ref points to target added in same patch",
		pointer ~= nil and newTarget ~= nil and pointer.properties.PrimaryPart == newTarget
	)
end

scenario("remove target id resets Ref property", function()
	fs.removeFile(ROOT .. "/src/shared/ZTargetScript.meta.json")
end)
do
	local rs = findMirrorChild(client.root, "ReplicatedStorage")
	local shared = findMirrorChild(rs, "Shared")
	local pointer = findMirrorChild(shared, "ARefPointer")
	local ptrChild = findMirrorChild(pointer, "Ptr")
	check(
		"removed target id clears Ref property on mirror",
		ptrChild ~= nil and ptrChild.properties.Value == nil
	)
end

scenario("edit a model file (.rbxmx) updates properties", function()
	write(
		"src/shared/PropModel.rbxmx",
		roblox.serializeModel({ buildSampleModel(false, 0.5, "updated") }, true)
	)
end, function(patch)
	return #patch.updated >= 1 and #patch.added == 0 and #patch.removed == 0
end)

scenario("add and edit a binary model file (.rbxm)", function()
	write("src/shared/BinModel.rbxm", roblox.serializeModel({ buildSampleModel(true, 0.1, "bin") }, false))
end, function(patch)
	return #patch.added == 1
end)
scenario("edit a binary model file (.rbxm)", function()
	write("src/shared/BinModel.rbxm", roblox.serializeModel({ buildSampleModel(true, 0.75, "bin2") }, false))
end, function(patch)
	return #patch.updated >= 1
end)

scenario("remove an init script (ModuleScript becomes a Folder)", function()
	fs.removeFile(ROOT .. "/src/shared/Lib/init.luau")
end)

scenario("edit the project file (a property)", function()
	local text = fs.readFile(PROJECT)
	fs.writeFile(PROJECT, (string.gsub(text, '"Gravity": 100', '"Gravity": 50')))
end)

-- A broken project file: an error, the tree stays, and the fix is an ordinary patch.
local good = fs.readFile(PROJECT)
fs.writeFile(PROJECT, "{ broken")
local err = waitFor(client, "error", 5)
check(
	"broken project file reports an error",
	err ~= nil and string.find(err.message, "invalid JSON", 1, true) ~= nil
)
scenario("fixed project file", function()
	fs.writeFile(PROJECT, (string.gsub(good, '"Gravity": 50', '"Gravity": 75')))
end)

scenario("branch switch: many files replaced at once", function()
	fs.removeDir(ROOT .. "/src/shared")
	for i = 1, 40 do
		write(`src/shared/Gen{i}/Module{i}.luau`, `return {i}\n`)
	end
	write("src/shared/Util.luau", "return 'back'\n")
end)

-- Randomized sequence of edits comparing the incremental mirror and sourcemap.json against a full snapshot.
do
	local rngState = 2463534242
	local function nextRand(max: number): number
		rngState = bit32.bxor(rngState, bit32.lshift(rngState, 13))
		rngState = bit32.bxor(rngState, bit32.rshift(rngState, 17))
		rngState = bit32.bxor(rngState, bit32.lshift(rngState, 5))
		return (rngState % max) + 1
	end

	local scripts: { string } = {}
	local folders: { string } = {}
	local metas: { string } = {}
	local initFolders: { string } = {}
	local models: { string } = {}
	local counter = 0

	local function ensureSyncAndSourcemap(label: string)
		local ok, diff = inSync(client)
		local smActual = fs.readFile(ROOT .. "/sourcemap.json")
		local smExpected = expectedSourcemap(PROJECT)
		check(
			label,
			ok and smActual == smExpected,
			if not ok then diff else "sourcemap.json mismatch after incremental update"
		)
	end

	local function stepScenario(label: string, mutate: () -> ())
		mutate()
		local patch = waitFor(client, "patch", 5)
		check(`{label} (received patch)`, patch ~= nil)
		task.wait(0.15)
		while waitFor(client, "patch", 0) do
		end
		ensureSyncAndSourcemap(label)
	end

	-- Seed a couple of initial items for randomized edits.
	stepScenario("fuzz seed folder and script", function()
		write("src/shared/FuzzBox/A.luau", "return 1\n")
		write("src/shared/FuzzBox/B.luau", "return 2\n")
		table.insert(folders, "src/shared/FuzzBox")
		table.insert(scripts, "src/shared/FuzzBox/A.luau")
		table.insert(scripts, "src/shared/FuzzBox/B.luau")
	end)

	-- A script that becomes a folder module keeps its instance (no add or remove): only its Source and the
	-- sourcemap's filePaths change.
	stepScenario("script becomes a folder module (A.luau -> A/init.luau)", function()
		fs.removeFile(ROOT .. "/src/shared/FuzzBox/A.luau")
		write("src/shared/FuzzBox/A/init.luau", "return 'folder module'\n")
	end)
	scripts[1] = "src/shared/FuzzBox/A/init.luau"

	for step = 1, 24 do
		counter += 1
		local op = nextRand(10)
		if op == 1 or #scripts == 0 then
			-- Create a new script (possibly inside a new nested folder).
			local dir = if #folders > 0 and nextRand(2) == 1
				then folders[nextRand(#folders)]
				else `src/shared/RandDir{counter}`
			if not fs.isDir(ROOT .. "/" .. dir) then
				table.insert(folders, dir)
			end
			local rel = `{dir}/Mod{counter}.luau`
			table.insert(scripts, rel)
			stepScenario(`fuzz #{step}: create script {rel}`, function()
				write(rel, `return {counter}\n`)
			end)
		elseif op == 2 then
			-- Modify an existing script.
			local rel = scripts[nextRand(#scripts)]
			stepScenario(`fuzz #{step}: modify script {rel}`, function()
				write(rel, `return "modified-{counter}"\n`)
			end)
		elseif op == 3 and #scripts > 1 then
			-- Rename a script.
			local idx = nextRand(#scripts)
			local oldRel = scripts[idx]
			local newRel = `{pathLib.parent(oldRel)}/Moved{counter}.luau`
			local oldMeta = string.gsub(oldRel, "%.luau$", ".meta.json")
			local metaIdx = table.find(metas, oldMeta)
			if metaIdx then
				table.remove(metas, metaIdx)
			end
			scripts[idx] = newRel
			stepScenario(`fuzz #{step}: rename script {oldRel} -> {newRel}`, function()
				fs.move(ROOT .. "/" .. oldRel, ROOT .. "/" .. newRel)
			end)
		elseif op == 4 and #scripts > 2 then
			-- Delete a script.
			local idx = nextRand(#scripts)
			local rel = table.remove(scripts, idx) :: string
			local adjMeta = string.gsub(rel, "%.luau$", ".meta.json")
			local metaIdx = table.find(metas, adjMeta)
			if metaIdx then
				table.remove(metas, metaIdx)
			end
			stepScenario(`fuzz #{step}: delete script {rel}`, function()
				fs.removeFile(ROOT .. "/" .. rel)
			end)
		elseif op == 5 then
			-- Create or edit adjacent .meta.json on an existing script.
			local targetScript = scripts[nextRand(#scripts)]
			local metaRel = string.gsub(targetScript, "%.luau$", ".meta.json")
			if not table.find(metas, metaRel) then
				table.insert(metas, metaRel)
			end
			stepScenario(`fuzz #{step}: upsert meta {metaRel}`, function()
				write(metaRel, `\{ "attributes": \{ "FuzzStep": {counter} \} \}\n`)
			end)
		elseif op == 6 and #metas > 0 then
			-- Delete an adjacent .meta.json.
			local idx = nextRand(#metas)
			local metaRel = table.remove(metas, idx) :: string
			stepScenario(`fuzz #{step}: delete meta {metaRel}`, function()
				fs.removeFile(ROOT .. "/" .. metaRel)
			end)
		elseif op == 7 then
			-- Toggle init.luau on a folder (Folder <-> ModuleScript) or add init.meta.json.
			if #initFolders > 0 and nextRand(2) == 1 then
				local idx = nextRand(#initFolders)
				local dir = table.remove(initFolders, idx) :: string
				if fs.isFile(ROOT .. "/" .. dir .. "/init.luau") then
					stepScenario(`fuzz #{step}: remove init.luau in {dir}`, function()
						fs.removeFile(ROOT .. "/" .. dir .. "/init.luau")
					end)
				end
			else
				local dir = `src/shared/InitDir{counter}`
				table.insert(initFolders, dir)
				table.insert(folders, dir)
				stepScenario(`fuzz #{step}: add folder with init.luau and init.meta.json {dir}`, function()
					write(`{dir}/init.luau`, `return \{ init = {counter} \}\n`)
					write(`{dir}/init.meta.json`, `\{ "attributes": \{ "InitOrder": {counter} \} \}\n`)
					write(`{dir}/Child.luau`, `return {counter}\n`)
				end)
				table.insert(scripts, `{dir}/Child.luau`)
			end
		elseif op == 8 then
			-- Create or update a .rbxmx model file.
			if #models > 0 and nextRand(2) == 1 then
				local mRel = models[nextRand(#models)]
				stepScenario(`fuzz #{step}: update model {mRel}`, function()
					write(
						mRel,
						roblox.serializeModel({ buildSampleModel(counter % 2 == 0, 0.2, `m{counter}`) }, true)
					)
				end)
			else
				local mRel = `src/shared/FuzzModel{counter}.rbxmx`
				table.insert(models, mRel)
				stepScenario(`fuzz #{step}: create model {mRel}`, function()
					write(mRel, roblox.serializeModel({ buildSampleModel(true, 0.1, `m{counter}`) }, true))
				end)
			end
		elseif op == 9 and #folders > 1 then
			-- Rename a folder (updating tracked paths inside it).
			local idx = nextRand(#folders)
			local oldDir = folders[idx]
			local newDir = `src/shared/MovedDir{counter}`
			folders[idx] = newDir
			local function rewritePrefix(list: { string })
				for i, item in list do
					if string.sub(item, 1, #oldDir + 1) == oldDir .. "/" then
						list[i] = newDir .. string.sub(item, #oldDir + 1)
					end
				end
			end
			rewritePrefix(scripts)
			rewritePrefix(metas)
			for i, d in initFolders do
				if d == oldDir then
					initFolders[i] = newDir
				end
			end
			stepScenario(`fuzz #{step}: rename folder {oldDir} -> {newDir}`, function()
				fs.move(ROOT .. "/" .. oldDir, ROOT .. "/" .. newDir)
			end)
		elseif #folders > 2 then
			-- Delete a folder and prune tracked children.
			local idx = nextRand(#folders)
			local dir = table.remove(folders, idx) :: string
			local function prune(list: { string })
				for i = #list, 1, -1 do
					if string.sub(list[i], 1, #dir + 1) == dir .. "/" then
						table.remove(list, i)
					end
				end
			end
			prune(scripts)
			prune(metas)
			local initIdx = table.find(initFolders, dir)
			if initIdx then
				table.remove(initFolders, initIdx)
			end
			stepScenario(`fuzz #{step}: delete folder {dir}`, function()
				fs.removeDir(ROOT .. "/" .. dir)
			end)
		else
			local mRel = `src/shared/FuzzModel{counter}.model.json`
			stepScenario(`fuzz #{step}: create json model {mRel}`, function()
				write(mRel, `\{ "className": "Part", "properties": \{ "Anchored": true \} \}\n`)
			end)
		end
	end
end

noPatch("glob-ignored file sends nothing", function()
	write("src/shared/Skip.ignored.luau", "return 0\n")
end)
noPatch("file outside the tree sends nothing", function()
	write("notes.md", "not part of the project\n")
end)
noPatch("a NotScriptable property change sends nothing", function()
	local text = fs.readFile(PROJECT)
	fs.writeFile(
		PROJECT,
		(string.gsub(text, '"UseFixedSimulation": "Enabled"', '"UseFixedSimulation": "Disabled"'))
	)
end)
do
	local state = status()
	local listed = state and table.find(state.rebuildNeeded, "game.Workspace.UseFixedSimulation") ~= nil
	check("/status says the place needs a rebuild for it", listed == true, serde.encode("json", state))
end

local second = connect()
check("second client gets the hello reply", waitFor(second, "welcome", 5) ~= nil)
check("second client gets a full sync", waitFor(second, "sync", 5) ~= nil)
local okSecond, secondDiff = inSync(second)
check("second client mirror equals the files", okSecond, secondDiff)

local function countInSync(st: any?): number
	local count = 0
	for _, entry in (if st and type(st.clients) == "table" then st.clients else {}) do
		if entry.inSync then
			count += 1
		end
	end
	return count
end

local state = waitForStatus(function(st)
	return type(st.clients) == "table" and #st.clients == 2 and countInSync(st) == 2
end, 5)
local clientsInSync = countInSync(state)
check(
	"status lists both clients in sync",
	state ~= nil and #state.clients == 2 and clientsInSync == 2,
	serde.encode("json", state)
)

-- Phase 3: log streaming, /logs filtering, /sync/wait, and bidirectional RPC + disconnect handling.
client.socket:send(serde.encode("json", {
	type = "logs",
	entries = {
		{ time = 1000, level = "output", message = "Hello Studio" },
		{ time = 1001, level = "warning", message = "Brake temperature high" },
		{ time = 1002, level = "error", message = "Missing wheel attachment" },
	},
}))
waitForStatus(function(st)
	return (st.lastLogSeq or 0) >= 3
end, 5)
do
	local res = net.request(`http://127.0.0.1:{PORT}/logs`)
	local data = serde.decode("json", res.body)
	check(
		"/logs returns streamed entries with monotonic seq",
		res.ok and #data.entries == 3 and data.seq == 3
	)

	local filtered = net.request(`http://127.0.0.1:{PORT}/logs?level=warning,error&contains=brake`)
	local fData = serde.decode("json", filtered.body)
	check(
		"/logs filters by level and case-insensitive substring",
		filtered.ok and #fData.entries == 1 and fData.entries[1].message == "Brake temperature high"
	)

	local since = net.request(`http://127.0.0.1:{PORT}/logs?since=2`)
	local sData = serde.decode("json", since.body)
	check(
		"/logs?since=2 returns only newer entries",
		since.ok and #sData.entries == 1 and sData.entries[1].seq == 3
	)

	local clrReq: net.FetchParams = { url = `http://127.0.0.1:{PORT}/logs/clear`, method = "POST" }
	local clr = net.request(clrReq)
	local after = serde.decode("json", net.request(`http://127.0.0.1:{PORT}/logs`).body)
	check(
		"/logs/clear empties buffer and keeps seq monotonic",
		clr.ok and #after.entries == 0 and after.seq == 3
	)
end

do
	local waitReq: net.FetchParams = {
		url = `http://127.0.0.1:{PORT}/sync/wait`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = '{"timeout":5}',
	}
	local wRes = net.request(waitReq)
	local wData = serde.decode("json", wRes.body)
	check("/sync/wait confirms in-sync status", wRes.ok and wData.ok == true)
end

-- RPC round-trip on `second` (most recently connected client).
task.spawn(function()
	local req = waitFor(second, "request", 5)
	if req then
		second.socket:send(serde.encode("json", {
			type = "response",
			id = req.id,
			ok = true,
			result = { value = "pong:" .. tostring(req.params.code), output = {}, seconds = 0.001 },
		}))
	end
end)
do
	local evalReq: net.FetchParams = {
		url = `http://127.0.0.1:{PORT}/eval`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = serde.encode("json", { code = "return 1+1" }),
	}
	local eRes = net.request(evalReq)
	local eData = serde.decode("json", eRes.body)
	check(
		"/eval forwards RPC to client and returns response",
		eRes.ok and eData.ok == true and eData.result.value == "pong:return 1+1"
	)
end

-- Disconnect while an RPC is in flight fails immediately instead of waiting for timeout.
task.spawn(function()
	local req = waitFor(second, "request", 5)
	if req then
		second.socket:close()
	end
end)
do
	local startedDisc = os.clock()
	local evalReq: net.FetchParams = {
		url = `http://127.0.0.1:{PORT}/eval`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = serde.encode("json", { code = "hang", timeout = 20 }),
	}
	local dRes = net.request(evalReq)
	local dData = serde.decode("json", dRes.body)
	check(
		"RPC fails immediately when client disconnects",
		not dRes.ok
			and (os.clock() - startedDisc) < 3
			and string.find(tostring(dData.error), "disconnected", 1, true) ~= nil
	)
	local afterDisc = waitForStatus(function(st)
		return type(st.clients) == "table" and #st.clients == 1
	end, 5)
	check(
		"status drops disconnected client",
		afterDisc ~= nil and #afterDisc.clients == 1,
		serde.encode("json", afterDisc)
	)
end

-- CLI subcommands against the live server: status, logs, eval, doctor, stop.
local function runCli(args: { string }): process.ExecResult
	if EXE then
		return process.exec(EXE, args)
	end
	local full = { "run", "src/main.luau" }
	table.move(args, 1, #args, 3, full)
	return process.exec("lune", full)
end

do
	local stCli = runCli({ "status", "--port", tostring(PORT), "--wait", "--json" })
	local okSt, stJson = pcall(serde.decode, "json" :: "json", stCli.stdout)
	check(
		"CLI `umbilical status --wait --json` succeeds",
		stCli.ok and okSt and stJson.ok == true,
		stCli.stdout .. stCli.stderr
	)

	client.socket:send(serde.encode("json", {
		type = "logs",
		entries = {
			{ time = os.time(), level = "warning", message = "CLI_LOG_CHECK_42" },
		},
	}))
	waitForStatus(function(st)
		return (st.lastLogSeq or 0) >= 4
	end, 5)
	local logCli =
		runCli({ "logs", "--port", tostring(PORT), "--level", "warning", "--contains", "cli_log_check" })
	check(
		"CLI `umbilical logs --level warning --contains` prints matching log",
		logCli.ok and string.find(logCli.stdout, "CLI_LOG_CHECK_42", 1, true) ~= nil,
		logCli.stdout .. logCli.stderr
	)

	local evalResponder = task.spawn(function()
		local req = waitFor(client, "request", 25)
		if req then
			client.socket:send(serde.encode("json", {
				type = "response",
				id = req.id,
				ok = true,
				result = { value = "cli-eval-ok", output = {}, seconds = 0.001 },
			}))
		end
	end)
	local evCli = runCli({ "eval", "return 'cli-eval-ok'", "--port", tostring(PORT) })
	pcall(task.cancel, evalResponder)
	check(
		"CLI `umbilical eval` returns evaluated value",
		evCli.ok and string.find(evCli.stdout, "cli-eval-ok", 1, true) ~= nil,
		evCli.stdout .. evCli.stderr
	)

	local docCli = runCli({ "doctor", PROJECT, "--port", tostring(PORT), "--json" })
	local okDoc, docJson = pcall(serde.decode, "json" :: "json", docCli.stdout)
	check(
		"CLI `umbilical doctor --json` reports checks",
		okDoc and type(docJson.checks) == "table" and #docJson.checks >= 3,
		docCli.stdout .. docCli.stderr
	)
end

table.sort(latencies)
if #latencies > 0 then
	print(
		string.format(
			"patch latency over %d changes: median %.0f ms, max %.0f ms (includes the 30 ms quiet wait)",
			#latencies,
			latencies[(#latencies + 1) // 2],
			latencies[#latencies]
		)
	)
end

pcall(client.socket.close, client.socket)
pcall(second.socket.close, second.socket)
if failures > 0 then
	print(`SERVE FAILED: {failures} check(s)`)
	finish(1)
end
do
	local stopCli = runCli({ "stop", "--port", tostring(PORT) })
	local stopped = stopCli.ok
	local waitStop = os.clock()
	while stopped and os.clock() - waitStop < 5 do
		local stillUp = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
		if not stillUp then
			break
		end
		task.wait(0.05)
	end
	server:kill()
	local stillListening = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
	check(
		"CLI `umbilical stop` stops the server",
		stopped and not stillListening,
		`stopCli.ok={stopped}, stillListening={stillListening}: {stopCli.stdout}{stopCli.stderr}`
	)
end

-- Model project serve (non-DataModel root mounted under ServerStorage) + --sourcemap + --no-sourcemap.
do
	local MODEL_PORT = PORT + 1
	local MODEL_ROOT = WORK .. "/model"
	local MODEL_PROJECT = MODEL_ROOT .. "/model.project.json"
	local CUSTOM_SM = WORK .. "/custom-sourcemap.json"
	fs.copy("tests/fixtures/full", MODEL_ROOT)

	local modelArgs = { "serve", MODEL_PROJECT, "--port", tostring(MODEL_PORT), "--sourcemap", CUSTOM_SM }
	local modelServer = if EXE
		then process.create(EXE, modelArgs)
		else process.create("lune", { "run", "src/main.luau", table.unpack(modelArgs) })

	local function stopModel()
		local req: net.FetchParams = { url = `http://127.0.0.1:{MODEL_PORT}/stop`, method = "POST" }
		pcall(net.request, req)
		local s = os.clock()
		while os.clock() - s < 3 do
			local ok = pcall(net.request, `http://127.0.0.1:{MODEL_PORT}/status`)
			if not ok then
				break
			end
			task.wait(0.05)
		end
		modelServer:kill()
	end

	local mStart = os.clock()
	local mReady = false
	while os.clock() - mStart < 20 do
		local ok, res = pcall(net.request, `http://127.0.0.1:{MODEL_PORT}/status`)
		if ok and res.ok then
			mReady = true
			break
		end
		task.wait(0.05)
	end
	check("model serve starts and answers /status", mReady)
	if mReady then
		local mClient = connect(MODEL_PORT)
		local mWelcome = waitFor(mClient, "welcome", 5)
		check(
			"model serve welcome has mount=ServerStorage",
			mWelcome ~= nil and mWelcome.mount == "ServerStorage"
		)
		local mSync = waitFor(mClient, "sync", 5)
		check("model serve sends full sync", mSync ~= nil)
		local okModelSync, modelDiff = inSync(mClient, MODEL_PROJECT)
		check("model serve mirror equals the files under ServerStorage", okModelSync, modelDiff)
		check(
			"serve --sourcemap writes custom path and skips default sourcemap.json",
			fs.isFile(CUSTOM_SM)
				and fs.readFile(CUSTOM_SM) == expectedSourcemap(MODEL_PROJECT)
				and not fs.isFile(MODEL_ROOT .. "/sourcemap.json")
		)

		fs.writeFile(MODEL_ROOT .. "/src/shared/Util.luau", "return 'model-edited'\n")
		local mPatch1 = waitFor(mClient, "patch", 5)
		task.wait(0.3)
		while waitFor(mClient, "patch", 0) do
		end
		local okM1, diffM1 = inSync(mClient, MODEL_PROJECT)
		check("model serve patches script edit", mPatch1 ~= nil and okM1, diffM1)

		fs.writeFile(MODEL_ROOT .. "/src/shared/ModelAdded.luau", "return 42\n")
		local mPatch2 = waitFor(mClient, "patch", 5)
		task.wait(0.3)
		while waitFor(mClient, "patch", 0) do
		end
		local okM2, diffM2 = inSync(mClient, MODEL_PROJECT)
		check(
			"model serve patches added script and updates custom sourcemap",
			mPatch2 ~= nil and okM2 and fs.readFile(CUSTOM_SM) == expectedSourcemap(MODEL_PROJECT),
			diffM2
		)

		local mText = fs.readFile(MODEL_PROJECT)
		fs.writeFile(MODEL_PROJECT, (string.gsub(mText, '"Max": 3', '"Max": 9')))
		local mPatch3 = waitFor(mClient, "patch", 5)
		task.wait(0.3)
		while waitFor(mClient, "patch", 0) do
		end
		local okM3, diffM3 = inSync(mClient, MODEL_PROJECT)
		check("model serve patches model.project.json attribute edit", mPatch3 ~= nil and okM3, diffM3)

		pcall(mClient.socket.close, mClient.socket)
	end
	stopModel()

	-- Verify --no-sourcemap writes no sourcemap.json.
	local NOSMAP_PORT = PORT + 2
	local NOSMAP_ROOT = WORK .. "/nosmap"
	fs.copy("tests/fixtures/full", NOSMAP_ROOT)
	local noArgs =
		{ "serve", NOSMAP_ROOT .. "/model.project.json", "--port", tostring(NOSMAP_PORT), "--no-sourcemap" }
	local noServer = if EXE
		then process.create(EXE, noArgs)
		else process.create("lune", { "run", "src/main.luau", table.unpack(noArgs) })
	local nStart = os.clock()
	local nReady = false
	while os.clock() - nStart < 20 do
		local ok, res = pcall(net.request, `http://127.0.0.1:{NOSMAP_PORT}/status`)
		if ok and res.ok then
			nReady = true
			break
		end
		task.wait(0.05)
	end
	check(
		"serve --no-sourcemap writes no sourcemap.json",
		nReady and not fs.isFile(NOSMAP_ROOT .. "/sourcemap.json")
	)
	local stopReq: net.FetchParams = { url = `http://127.0.0.1:{NOSMAP_PORT}/stop`, method = "POST" }
	pcall(net.request, stopReq)
	local nWait = os.clock()
	while os.clock() - nWait < 3 do
		if not pcall(net.request, `http://127.0.0.1:{NOSMAP_PORT}/status`) then
			break
		end
		task.wait(0.05)
	end
	noServer:kill()
end

if failures > 0 then
	print(`SERVE FAILED: {failures} check(s)`)
	process.exit(1)
end
print("SERVE OK")
process.exit(0)
