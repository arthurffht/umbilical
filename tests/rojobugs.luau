--!strict
-- Rojo bug suite: reproduces open bugs of Rojo 7.7.1 and verifies that Umbilical does not have them.
--
--   lune run tests/rojobugs.luau [--exe <umbilical.exe>]

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local pathLib = require("../src/lib/path")
local snapshotLib = require("../src/lib/snapshot")
local tree = require("../src/lib/tree")
local values = require("../src/lib/values")
local vfsLib = require("../src/lib/vfs")
local wire = require("../src/lib/wire")

type Snapshot = snapshotLib.Snapshot

local exeIndex = table.find(process.args, "--exe")
local EXE = if exeIndex then process.args[exeIndex + 1] else nil
local WORK = pathLib.absolute("build/rojobugs-test")
local NO_TRAY = { env = { UMBILICAL_NO_TRAY = "1" } }
local UTF8_BOM = "\239\187\191"

-- Cases whose fix is not small/local yet (expected to exit 0 until fixed).
local EXPECTED_FAILURES: { [string]: string } = {
	["#1336 serve keeps the decodable attributes of a StyleSheet with a TweenInfo token"] = "needs models sent to "
		.. "the plugin as rbxm bytes (roadmap phase 9)",
}

local failures = 0
local expectedFailureCount = 0

local function check(name: string, ok: boolean, detail: string?)
	if not ok and EXPECTED_FAILURES[name] then
		print(`xfail {name}: {EXPECTED_FAILURES[name]}{if detail then " (" .. detail .. ")" else ""}`)
		expectedFailureCount += 1
		return
	elseif ok and EXPECTED_FAILURES[name] then
		print(`FAIL {name}: passes now, remove it from EXPECTED_FAILURES`)
		failures += 1
		return
	end
	print(`{if ok then "ok  " else "FAIL"} {name}{if detail and not ok then ": " .. detail else ""}`)
	if not ok then
		failures += 1
	end
end

local function skip(name: string, reason: string)
	print(`skip {name}: {reason}`)
end

if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
fs.writeDir(WORK)

local function writeFile(filePath: string, contents: string)
	local parent = pathLib.parent(filePath)
	if not fs.isDir(parent) then
		fs.writeDir(parent)
	end
	fs.writeFile(filePath, contents)
end

local function runCli(args: { string }): process.ExecResult
	if EXE then
		return process.exec(EXE, args)
	end
	local full = { "run", "src/main.luau" }
	table.move(args, 1, #args, #full + 1, full)
	return process.exec("lune", full)
end

-- Free port picker seeded from time and checkout path so parallel worktrees never collide.
local portCounter = 0
local function pickFreePort(): number
	portCounter += 1
	local seed = os.time() * 997 + math.floor((os.clock() % 1000) * 1000) + portCounter * 37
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
	error("could not find a free port for tests/rojobugs.luau")
end

-- Mirror client (reused from tests/serve.luau).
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
	queue: { { message: any, at: number } },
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

local function compareMirror(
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
			compareMirror(a[i], b[i], `{where}.{a[i].name}`, out, refs, mirrorBySnap, refChecks)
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

local function inSync(client: Client, projectFile: string): (boolean, string?)
	local files = vfsLib.new()
	local disk = snapshotLib.fromProject(projectFile, files)
	local target, label = mountedMirror(client, disk)
	if not target then
		return false, `missing {label} in mirror`
	end
	local diffs: { string } = {}
	local refs = tree.refTargets(disk)
	local mirrorBySnap: { [Snapshot]: Mirror } = {}
	local refChecks: { RefCheck } = {}
	compareMirror(target, disk, label, diffs, refs, mirrorBySnap, refChecks)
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
	if #diffs == 0 then
		return true, nil
	end
	return false, table.concat(diffs, "; ", 1, math.min(#diffs, 5))
end

local function findChild(parent: Mirror?, name: string): Mirror?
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

local function findPath(root: Mirror?, path: { string }): Mirror?
	local cur: Mirror? = root
	for _, name in path do
		cur = findChild(cur, name)
		if not cur then
			return nil
		end
	end
	return cur
end

local function findInstancePath(root: roblox.Instance, path: { string }): roblox.Instance?
	local cur: roblox.Instance? = root
	for _, name in path do
		if not cur then
			return nil
		end
		cur = cur:FindFirstChild(name)
	end
	return cur
end

type ServeSession = {
	port: number,
	projectFile: string,
	client: Client,
	status: () -> any?,
	waitFor: (kind: string, timeout: number) -> (any?, number),
	drainPatches: (settleSeconds: number?) -> (),
	settle: (quietSeconds: number, maxSeconds: number) -> number,
	stop: () -> boolean,
}

local function requestStop(port: number)
	local request: net.FetchParams = {
		url = `http://127.0.0.1:{port}/stop`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = "{}",
	}
	pcall(net.request, request)
end

local function startServe(projectFile: string): ServeSession
	local port = pickFreePort()
	local args = { "serve", projectFile, "--port", tostring(port), "--no-sourcemap" }
	local server = if EXE
		then process.create(EXE, args, NO_TRAY)
		else process.create("lune", { "run", "src/main.luau", table.unpack(args) }, NO_TRAY)

	local function drainStream(stream: typeof(server.stdout))
		task.spawn(function()
			while true do
				local chunk = stream:read()
				if chunk == nil or chunk == "" then
					break
				end
			end
		end)
	end
	drainStream(server.stdout)
	drainStream(server.stderr)

	local function getStatus(): any?
		local ok, response = pcall(net.request, `http://127.0.0.1:{port}/status`)
		if ok and response.ok then
			return serde.decode("json", response.body)
		end
		return nil
	end

	local expectedProjectLower = string.lower(projectFile)
	local started = os.clock()
	while true do
		local st = getStatus()
		if
			st
			and type(st.projectFile) == "string"
			and string.lower(st.projectFile) == expectedProjectLower
		then
			break
		end
		if os.clock() - started > 20 then
			requestStop(port)
			server:kill()
			error(`server did not start for {projectFile}`)
		end
		task.wait(0.03)
	end

	local socket = net.socket(`ws://127.0.0.1:{port}`)
	local client: Client = { socket = socket, queue = {}, byId = {}, root = nil, mount = nil, revision = 0 }
	socket:send(serde.encode("json", {
		type = "hello",
		protocol = 1,
		client = "tests/rojobugs.luau",
		placeId = 0,
		placeName = "rojobugs",
		capabilities = {},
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

	local function waitFor(kind: string, timeout: number): (any?, number)
		local waitStart = os.clock()
		while true do
			for i, entry in client.queue do
				if entry.message.type == kind then
					table.remove(client.queue, i)
					return entry.message, entry.at
				end
			end
			if os.clock() - waitStart >= timeout then
				return nil, 0
			end
			task.wait(0.005)
		end
	end

	local function drainPatches(settleSeconds: number?)
		task.wait(settleSeconds or 0.35)
		while waitFor("patch", 0) do
		end
	end

	-- Consumes patches until none arrives for `quietSeconds` (at most `maxSeconds`); returns how many it saw.
	local function settle(quietSeconds: number, maxSeconds: number): number
		local count = 0
		local settleStart = os.clock()
		while os.clock() - settleStart < maxSeconds do
			if waitFor("patch", quietSeconds) then
				count += 1
			else
				break
			end
		end
		return count
	end

	local function stop(): boolean
		pcall(function()
			socket:close()
		end)
		requestStop(port)
		local stopStart = os.clock()
		while os.clock() - stopStart < 3 do
			local ok = pcall(net.request, `http://127.0.0.1:{port}/status`)
			if not ok then
				server:kill()
				return true
			end
			task.wait(0.05)
		end
		server:kill()
		return false
	end

	waitFor("welcome", 5)
	waitFor("sync", 5)

	return {
		port = port,
		projectFile = projectFile,
		client = client,
		status = getStatus,
		waitFor = waitFor,
		drainPatches = drainPatches,
		settle = settle,
		stop = stop,
	}
end

-- =============================================================================
-- Build-level cases
-- =============================================================================

do
	-- Rojo #1307: UTF-8 BOM causes JSON parsing failure.
	-- Rojo passes raw bytes with a leading UTF-8 BOM (EF BB BF) straight to serde_json, failing to parse project,
	-- model, meta and JSON module files. Umbilical must strip the BOM and build the expected instances and values.
	local dir = `{WORK}/case1307`
	local projFile = `{dir}/default.project.json`
	local outFile = `{dir}/out.rbxl`
	writeFile(
		projFile,
		UTF8_BOM
			.. '{"name":"BomTest","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"src"}}}}'
	)
	writeFile(
		`{dir}/src/X.model.json`,
		UTF8_BOM .. '{"className":"Part","properties":{"Anchored":true,"Transparency":0.25}}'
	)
	writeFile(
		`{dir}/src/Folder/init.meta.json`,
		UTF8_BOM .. '{"className":"Configuration","attributes":{"BomAttr":"ok"}}'
	)
	writeFile(`{dir}/src/Data.json`, UTF8_BOM .. '{"answer":42,"ok":true}')

	local res = runCli({ "build", projFile, "-o", outFile })
	local ok = false
	local detail: string? = nil
	if not res.ok then
		detail = res.stdout .. res.stderr
	else
		local place = roblox.deserializePlace(fs.readFile(outFile))
		local xPart = findInstancePath(place, { "ReplicatedStorage", "Src", "X" }) :: any
		local folder = findInstancePath(place, { "ReplicatedStorage", "Src", "Folder" })
		local dataMod = findInstancePath(place, { "ReplicatedStorage", "Src", "Data" }) :: any
		ok = xPart ~= nil
			and xPart.ClassName == "Part"
			and xPart.Anchored == true
			and math.abs(xPart.Transparency - 0.25) < 1e-4
			and folder ~= nil
			and folder.ClassName == "Configuration"
			and folder:GetAttribute("BomAttr") == "ok"
			and dataMod ~= nil
			and dataMod.ClassName == "ModuleScript"
			and string.find(dataMod.Source, "answer = 42", 1, true) ~= nil
			and string.find(dataMod.Source, "ok = true", 1, true) ~= nil
		if not ok then
			detail = "built instances or values did not match"
		end
	end
	check("#1307 UTF-8 BOM in project, model, meta and json module", ok, detail)
end

do
	-- Rojo #1356: Color3uint8 property fails to resolve in project files.
	-- Rojo's AmbiguousValue::resolve rejects `"Color3uint8": [91, 154, 76]` even though Rojo syncback emits it.
	-- Umbilical must accept both `"Color": {"Color3uint8": [91, 154, 76]}` and `"Color3uint8": [91, 154, 76]`
	-- and produce Color = Color3.fromRGB(91, 154, 76).
	local dir = `{WORK}/case1356`
	local projFile = `{dir}/default.project.json`
	local outFile = `{dir}/out.rbxl`
	writeFile(
		projFile,
		[[{
	"name": "Color3uint8Test",
	"tree": {
		"$className": "DataModel",
		"Workspace": {
			"$className": "Workspace",
			"ExplicitPart": {
				"$className": "Part",
				"$properties": { "Color": { "Color3uint8": [91, 154, 76] } }
			},
			"ImplicitPart": {
				"$className": "Part",
				"$properties": { "Color3uint8": [91, 154, 76] }
			}
		}
	}
}]]
	)

	local res = runCli({ "build", projFile, "-o", outFile })
	local ok = false
	local detail: string? = nil
	if not res.ok then
		detail = res.stdout .. res.stderr
	else
		local place = roblox.deserializePlace(fs.readFile(outFile))
		local expPart = findInstancePath(place, { "Workspace", "ExplicitPart" }) :: any
		local impPart = findInstancePath(place, { "Workspace", "ImplicitPart" }) :: any
		local expected = (roblox :: any).Color3.fromRGB(91, 154, 76)
		local function sameColor(a: any, b: any): boolean
			local kind: string = typeof(a)
			return kind == "Color3"
				and math.abs(a.R - b.R) < 1e-4
				and math.abs(a.G - b.G) < 1e-4
				and math.abs(a.B - b.B) < 1e-4
		end
		ok = expPart ~= nil
			and impPart ~= nil
			and sameColor(expPart.Color, expected)
			and sameColor(impPart.Color, expected)
		if not ok then
			detail = `Explicit={if expPart then tostring(expPart.Color) else "nil"}, Implicit={if impPart
				then tostring(impPart.Color)
				else "nil"}`
		end
	end
	check("#1356 Color3uint8 explicit and implicit on Part", ok, detail)
end

do
	-- Rojo #1017: Tags in .model.json and init.meta.json are not applied.
	-- Rojo failed to apply Tags in certain model/meta files. Umbilical must apply Tags from both `.model.json`
	-- and `init.meta.json` onto the built instances.
	local dir = `{WORK}/case1017`
	local projFile = `{dir}/default.project.json`
	local outFile = `{dir}/out.rbxl`
	writeFile(
		projFile,
		'{"name":"TagsTest","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"src"}}}}'
	)
	writeFile(
		`{dir}/src/TaggedModel.model.json`,
		'{"className":"Part","properties":{"Tags":["Hello","World"]}}'
	)
	writeFile(`{dir}/src/TaggedDir/init.meta.json`, '{"properties":{"Tags":["MetaOne","MetaTwo"]}}')
	writeFile(`{dir}/src/TaggedDir/Child.luau`, "return 1\n")

	local res = runCli({ "build", projFile, "-o", outFile })
	local ok = false
	local detail: string? = nil
	if not res.ok then
		detail = res.stdout .. res.stderr
	else
		local place = roblox.deserializePlace(fs.readFile(outFile))
		local modelInst = findInstancePath(place, { "ReplicatedStorage", "Src", "TaggedModel" })
		local dirInst = findInstancePath(place, { "ReplicatedStorage", "Src", "TaggedDir" })
		ok = modelInst ~= nil
			and modelInst:HasTag("Hello")
			and modelInst:HasTag("World")
			and #modelInst:GetTags() == 2
			and dirInst ~= nil
			and dirInst:HasTag("MetaOne")
			and dirInst:HasTag("MetaTwo")
			and #dirInst:GetTags() == 2
		if not ok then
			detail = "expected tags were missing on built instances"
		end
	end
	check("#1017 Tags in .model.json and init.meta.json", ok, detail)
end

do
	-- Rojo #1318: Robux symbol (U+E002) and emojis corrupted or lost.
	-- Rojo mishandled private-use U+E002 and emojis in properties/names. Umbilical must preserve them byte for
	-- byte in both `build` (.rbxl and .rbxlx) and the `serve` sync message.
	local robux = utf8.char(0xE002)
	local emoji = utf8.char(0x1F600)
	local labelName = "Pay" .. robux .. emoji
	local labelText = "Price: " .. robux .. "100 " .. emoji

	local dir = `{WORK}/case1318`
	local projFile = `{dir}/default.project.json`
	local outRbxl = `{dir}/out.rbxl`
	local outRbxlx = `{dir}/out.rbxlx`
	writeFile(
		projFile,
		serde.encode("json", {
			name = "RobuxUtf8Test",
			tree = {
				["$className"] = "DataModel",
				StarterGui = {
					["$className"] = "StarterGui",
					Gui = {
						["$className"] = "ScreenGui",
						[labelName] = {
							["$className"] = "TextLabel",
							["$properties"] = { Text = labelText },
						},
					},
				},
			},
		})
	)

	local resBin = runCli({ "build", projFile, "-o", outRbxl })
	local resXml = runCli({ "build", projFile, "-o", outRbxlx })
	local buildOk = false
	local detail: string? = nil
	if not resBin.ok or not resXml.ok then
		detail = resBin.stdout .. resBin.stderr .. resXml.stdout .. resXml.stderr
	else
		local placeBin = roblox.deserializePlace(fs.readFile(outRbxl))
		local placeXml = roblox.deserializePlace(fs.readFile(outRbxlx))
		local lblBin = findInstancePath(placeBin, { "StarterGui", "Gui", labelName }) :: any
		local lblXml = findInstancePath(placeXml, { "StarterGui", "Gui", labelName }) :: any
		buildOk = lblBin ~= nil
			and lblBin.Name == labelName
			and lblBin.Text == labelText
			and lblXml ~= nil
			and lblXml.Name == labelName
			and lblXml.Text == labelText
		if not buildOk then
			detail = "U+E002 / emoji mismatch in built place"
		end
	end

	local serveOk = false
	if buildOk then
		local srv = startServe(projFile)
		local mirrorLbl = findPath(srv.client.root, { "StarterGui", "Gui", labelName })
		serveOk = mirrorLbl ~= nil and mirrorLbl.name == labelName and mirrorLbl.properties.Text == labelText
		if not serveOk then
			detail = "U+E002 / emoji mismatch in serve sync message"
		end
		srv.stop()
	end
	check("#1318 Robux U+E002 and emoji survive build and serve", buildOk and serveOk, detail)
end

do
	-- Rojo #1219: Crash when syncing StyleSheet / StyleRule with PropertiesSerialize.
	-- Rojo panicked or failed when reading/syncing StyleSheet + StyleRule models. Umbilical must build the
	-- `.rbxmx` and `serve` must sync it without crashing (`/status` still answers).
	local probeXml =
		'<roblox version="4"><Item class="StyleSheet" referent="0"><Properties><string name="Name">Sheet</string></Properties><Item class="StyleRule" referent="1"><Properties><string name="Name">Rule</string><string name="Selector">.Btn</string><BinaryString name="PropertiesSerialize">AQAAAA==</BinaryString></Properties></Item></Item></roblox>'
	local canReadStyleRule = pcall(roblox.deserializeModel, probeXml)
	if not canReadStyleRule then
		skip("#1219 StyleSheet with StyleRule (.rbxmx) build and serve", "Lune cannot deserialize StyleRule")
	else
		local dir = `{WORK}/case1219`
		local projFile = `{dir}/default.project.json`
		local outFile = `{dir}/out.rbxl`
		writeFile(
			projFile,
			'{"name":"StyleTest","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"src"}}}}'
		)
		writeFile(`{dir}/src/Theme.rbxmx`, probeXml)

		local res = runCli({ "build", projFile, "-o", outFile })
		local buildOk = false
		local detail: string? = nil
		if not res.ok then
			detail = res.stdout .. res.stderr
		else
			local place = roblox.deserializePlace(fs.readFile(outFile))
			local rule = findInstancePath(place, { "ReplicatedStorage", "Src", "Theme", "Rule" }) :: any
			buildOk = rule ~= nil and rule.ClassName == "StyleRule" and rule.Selector == ".Btn"
			if not buildOk then
				detail = "StyleRule missing or Selector mismatch in build"
			end
		end

		local serveOk = false
		if buildOk then
			local srv = startServe(projFile)
			local st = srv.status()
			local mirrorRule = findPath(srv.client.root, { "ReplicatedStorage", "Src", "Theme", "Rule" })
			local okSync = inSync(srv.client, projFile)
			serveOk = st ~= nil
				and mirrorRule ~= nil
				and mirrorRule.className == "StyleRule"
				and mirrorRule.properties.Selector == ".Btn"
				and okSync
			if not serveOk then
				detail = "StyleRule serve sync or /status failed"
			end
			srv.stop()
		end
		check("#1219 StyleSheet with StyleRule (.rbxmx) build and serve", buildOk and serveOk, detail)
	end
end

-- =============================================================================
-- Serve-level cases
-- =============================================================================

do
	-- Rojo #1332: Removing a property from a .model.json keeps its old value while serving.
	-- Rojo did not reset a removed property in `.model.json` on incremental sync. Umbilical must emit a patch
	-- that resets the removed property and keep the mirror equal to a fresh snapshot.
	local dir = `{WORK}/case1332`
	local projFile = `{dir}/default.project.json`
	local modelFile = `{dir}/src/Part.model.json`
	writeFile(
		projFile,
		'{"name":"RemovePropTest","tree":{"$className":"DataModel","Workspace":{"$className":"Workspace","Src":{"$path":"src"}}}}'
	)
	writeFile(modelFile, '{"className":"Part","properties":{"Anchored":true,"Transparency":0.5}}')

	local srv = startServe(projFile)
	local partBefore = findPath(srv.client.root, { "Workspace", "Src", "Part" })
	local initialOk = partBefore ~= nil
		and partBefore.properties.Anchored == true
		and partBefore.properties.Transparency == 0.5

	writeFile(modelFile, '{"className":"Part","properties":{"Anchored":true}}')
	local patch = srv.waitFor("patch", 5)
	srv.drainPatches()

	local resetOk = false
	if patch then
		for _, upd in patch.updated do
			if partBefore and upd.id == partBefore.id and table.find(upd.reset, "Transparency") ~= nil then
				resetOk = true
			end
		end
	end
	local synced, diff = inSync(srv.client, projFile)
	local partAfter = findPath(srv.client.root, { "Workspace", "Src", "Part" })
	local ok = initialOk
		and patch ~= nil
		and resetOk
		and partAfter ~= nil
		and partAfter.properties.Transparency == nil
		and synced
	srv.stop()
	check(
		"#1332 removing property from .model.json resets it while serving",
		ok,
		if not ok then (diff or "missing reset patch for Transparency") else nil
	)
end

do
	-- Rojo #1292: PrimaryPart lost or broken when editing a .model.json while serving.
	-- Rojo lost or failed to preserve Ref properties (Rojo_Target_PrimaryPart -> Rojo_Id) when editing a
	-- `.model.json`. Umbilical must keep PrimaryPart pointing to the child Part's instance id across edits.
	local dir = `{WORK}/case1292`
	local projFile = `{dir}/default.project.json`
	local modelFile = `{dir}/src/Assembly.model.json`
	writeFile(
		projFile,
		'{"name":"PrimaryPartTest","tree":{"$className":"DataModel","Workspace":{"$className":"Workspace","Src":{"$path":"src"}}}}'
	)
	writeFile(
		modelFile,
		[[{
	"className": "Model",
	"attributes": { "Rojo_Target_PrimaryPart": "assembly-body" },
	"children": [
		{
			"name": "Body",
			"className": "Part",
			"attributes": { "Rojo_Id": "assembly-body" },
			"properties": { "Anchored": true }
		},
		{
			"name": "Alt",
			"className": "Part",
			"attributes": { "Rojo_Id": "assembly-alt" },
			"properties": { "Anchored": true }
		}
	]
}]]
	)

	local srv = startServe(projFile)
	local modelBefore = findPath(srv.client.root, { "Workspace", "Src", "Assembly" })
	local bodyBefore = findChild(modelBefore, "Body")
	local altBefore = findChild(modelBefore, "Alt")
	local bodyId = if bodyBefore then bodyBefore.id else ""
	local altId = if altBefore then altBefore.id else ""
	local initOk = modelBefore ~= nil
		and bodyBefore ~= nil
		and altBefore ~= nil
		and modelBefore.properties.PrimaryPart == bodyBefore

	-- Edit another property on the Model while keeping PrimaryPart pointing to Body.
	writeFile(
		modelFile,
		[[{
	"className": "Model",
	"properties": { "LevelOfDetail": "StreamingMesh" },
	"attributes": { "Rojo_Target_PrimaryPart": "assembly-body" },
	"children": [
		{
			"name": "Body",
			"className": "Part",
			"attributes": { "Rojo_Id": "assembly-body" },
			"properties": { "Anchored": true }
		},
		{
			"name": "Alt",
			"className": "Part",
			"attributes": { "Rojo_Id": "assembly-alt" },
			"properties": { "Anchored": true }
		}
	]
}]]
	)
	local patch1 = srv.waitFor("patch", 5)
	srv.drainPatches()
	local modelAfter1 = findPath(srv.client.root, { "Workspace", "Src", "Assembly" })
	local bodyAfter1 = findChild(modelAfter1, "Body")
	local sync1, diff1 = inSync(srv.client, projFile)
	local notReset = patch1 ~= nil
	if patch1 then
		for _, upd in patch1.updated do
			if modelBefore and upd.id == modelBefore.id and table.find(upd.reset, "PrimaryPart") ~= nil then
				notReset = false
			end
		end
	end
	local edit1Ok = initOk
		and notReset
		and modelAfter1 ~= nil
		and bodyAfter1 ~= nil
		and bodyAfter1.id == bodyId
		and modelAfter1.properties.PrimaryPart == bodyAfter1
		and sync1

	-- Also update Rojo_Target_PrimaryPart to point to Alt and check the patch carries Ref -> Alt's id.
	writeFile(
		modelFile,
		[[{
	"className": "Model",
	"properties": { "LevelOfDetail": "StreamingMesh" },
	"attributes": { "Rojo_Target_PrimaryPart": "assembly-alt" },
	"children": [
		{
			"name": "Body",
			"className": "Part",
			"attributes": { "Rojo_Id": "assembly-body" },
			"properties": { "Anchored": true }
		},
		{
			"name": "Alt",
			"className": "Part",
			"attributes": { "Rojo_Id": "assembly-alt" },
			"properties": { "Anchored": true }
		}
	]
}]]
	)
	local patch2 = srv.waitFor("patch", 5)
	srv.drainPatches()
	local modelAfter2 = findPath(srv.client.root, { "Workspace", "Src", "Assembly" })
	local altAfter2 = findChild(modelAfter2, "Alt")
	local sync2, diff2 = inSync(srv.client, projFile)
	local patchHasRef = false
	if patch2 then
		for _, upd in patch2.updated do
			if
				modelBefore
				and upd.id == modelBefore.id
				and type(upd.changed.PrimaryPart) == "table"
				and upd.changed.PrimaryPart.Ref == altId
			then
				patchHasRef = true
			end
		end
	end
	local edit2Ok = patchHasRef
		and modelAfter2 ~= nil
		and altAfter2 ~= nil
		and altAfter2.id == altId
		and modelAfter2.properties.PrimaryPart == altAfter2
		and sync2

	srv.stop()
	check(
		"#1292 PrimaryPart preserved and patched when editing .model.json",
		edit1Ok and edit2Ok,
		diff1 or diff2 or "PrimaryPart ref did not match expected target id"
	)
end

do
	-- Rojo #1309 / #1338 / #1305: Serve panics/crashes when deleting .luau files or folders.
	-- Rojo panics when deleting `.luau` files, deleting a folder right after creation, or deleting a required
	-- `$path` folder. Umbilical must stay alive (`/status` answers after each step), report an error on missing
	-- required `$path`, and recover when restored.
	local dir = `{WORK}/case1309`
	local projFile = `{dir}/default.project.json`
	writeFile(
		projFile,
		[[{
	"name": "DeleteChurnTest",
	"tree": {
		"$className": "DataModel",
		"ReplicatedStorage": {
			"$className": "ReplicatedStorage",
			"Src": { "$path": "src" },
			"Required": { "$path": "required" }
		}
	}
}]]
	)
	writeFile(`{dir}/src/Victim.luau`, "return 'victim'\n")
	writeFile(`{dir}/required/Keep.luau`, "return 'keep'\n")

	local srv = startServe(projFile)
	local step1Ok = srv.status() ~= nil

	-- 1. Delete a .luau file while serving.
	fs.removeFile(`{dir}/src/Victim.luau`)
	local p1 = srv.waitFor("patch", 5)
	srv.drainPatches()
	local st1 = srv.status()
	local s1, d1 = inSync(srv.client, projFile)
	step1Ok = step1Ok and p1 ~= nil and st1 ~= nil and s1

	-- 2. Create a folder with a script and delete it immediately.
	writeFile(`{dir}/src/Ephemeral/Sub/Mod.luau`, "return 1\n")
	fs.removeDir(`{dir}/src/Ephemeral`)
	task.wait(0.5)
	while srv.waitFor("patch", 0) do
	end
	local st2 = srv.status()
	local s2, d2 = inSync(srv.client, projFile)
	local step2Ok = st2 ~= nil and s2

	-- 3. Delete a folder right after it finished syncing.
	writeFile(`{dir}/src/ShortLived/A.luau`, "return 'a'\n")
	local p3a = srv.waitFor("patch", 5)
	srv.drainPatches()
	fs.removeDir(`{dir}/src/ShortLived`)
	local p3b = srv.waitFor("patch", 5)
	srv.drainPatches()
	local st3 = srv.status()
	local s3, d3 = inSync(srv.client, projFile)
	local step3Ok = p3a ~= nil and p3b ~= nil and st3 ~= nil and s3

	-- 4. Delete the folder of a required $path -> error reported, server stays alive.
	fs.removeDir(`{dir}/required`)
	local errMsg = srv.waitFor("error", 5)
	local st4 = srv.status()
	local step4Ok = errMsg ~= nil
		and type(errMsg.message) == "string"
		and st4 ~= nil
		and type(st4.lastError) == "string"

	-- 5. Restore the required $path folder -> server recovers cleanly.
	writeFile(`{dir}/required/Keep.luau`, "return 'restored'\n")
	local p5 = srv.waitFor("patch", 5)
	srv.drainPatches()
	local st5 = srv.status()
	local s5, d5 = inSync(srv.client, projFile)
	local keepNode = findPath(srv.client.root, { "ReplicatedStorage", "Required", "Keep" })
	local step5Ok = p5 ~= nil
		and st5 ~= nil
		and st5.lastError == nil
		and s5
		and keepNode ~= nil
		and keepNode.properties.Source == "return 'restored'\n"

	srv.stop()
	check(
		"#1309/#1338/#1305 deleting files, ephemeral folders, and required $path without stopping",
		step1Ok and step2Ok and step3Ok and step4Ok and step5Ok,
		d1 or d2 or d3 or d5 or `steps=({step1Ok},{step2Ok},{step3Ok},{step4Ok},{step5Ok})`
	)
end

do
	-- Rojo #640: Case-only folder rename does not update instance name while serving.
	-- Renaming `shared` -> `Shared` while serving left `shared` stale or broke on case-insensitive filesystems.
	-- Umbilical must update the mirror to show `Shared`.
	local dir = `{WORK}/case640`
	local projFile = `{dir}/default.project.json`
	writeFile(
		projFile,
		'{"name":"CaseRenameTest","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"src"}}}}'
	)
	writeFile(`{dir}/src/shared/Util.luau`, "return 'util'\n")

	local srv = startServe(projFile)
	local beforeNode = findPath(srv.client.root, { "ReplicatedStorage", "Src", "shared" })

	local movedDirect = pcall(fs.move, `{dir}/src/shared`, `{dir}/src/Shared`)
	if not movedDirect then
		fs.move(`{dir}/src/shared`, `{dir}/src/__tmp_shared`)
		fs.move(`{dir}/src/__tmp_shared`, `{dir}/src/Shared`)
	else
		-- Verify OS actually changed the casing on disk; if not, force two-step rename.
		local entries = fs.readDir(`{dir}/src`)
		if not table.find(entries, "Shared") then
			fs.move(`{dir}/src/shared`, `{dir}/src/__tmp_shared`)
			fs.move(`{dir}/src/__tmp_shared`, `{dir}/src/Shared`)
		end
	end

	local patch = srv.waitFor("patch", 5)
	srv.drainPatches()
	local oldGone = findPath(srv.client.root, { "ReplicatedStorage", "Src", "shared" }) == nil
	local newNode = findPath(srv.client.root, { "ReplicatedStorage", "Src", "Shared" })
	local synced, diff = inSync(srv.client, projFile)
	srv.stop()
	check(
		"#640 case-only folder rename (shared -> Shared) while serving",
		beforeNode ~= nil and patch ~= nil and oldGone and newNode ~= nil and synced,
		diff or `oldGone={oldGone}, newNode={newNode ~= nil}`
	)
end

do
	-- Rojo #1359: Nested project whose $path uses .. fails to watch external files.
	-- A nested `*.project.json` inside a subfolder whose `$path` uses `..` to reach files outside that folder
	-- did not get watcher updates in Rojo. Umbilical must sync edits to those external files.
	local dir = `{WORK}/case1359`
	local projFile = `{dir}/proj/default.project.json`
	local extFile = `{dir}/outside/ExtMod.luau`
	writeFile(
		projFile,
		'{"name":"DotDotNestedTest","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"src"}}}}'
	)
	writeFile(
		`{dir}/proj/src/sub/Nested.project.json`,
		'{"name":"Nested","tree":{"$className":"Folder","Ext":{"$path":"../../../outside"}}}'
	)
	writeFile(extFile, "return 'v1'\n")

	local srv = startServe(projFile)
	local extPath = { "ReplicatedStorage", "Src", "sub", "Nested", "Ext", "ExtMod" }
	-- The mirror updates nodes in place, so read the value now.
	local beforeNode = findPath(srv.client.root, extPath)
	local beforeSource = if beforeNode then beforeNode.properties.Source else nil

	writeFile(extFile, "return 'v2'\n")
	local patch = srv.waitFor("patch", 5)
	srv.drainPatches()
	local afterNode = findPath(srv.client.root, extPath)
	local afterSource = if afterNode then afterNode.properties.Source else nil
	local synced, diff = inSync(srv.client, projFile)
	srv.stop()
	check(
		"#1359 nested project using .. $path syncs external file edits",
		beforeSource == "return 'v1'\n" and patch ~= nil and afterSource == "return 'v2'\n" and synced,
		diff or `before={beforeSource}, patch={patch ~= nil}, after={afterSource}`
	)
end

do
	-- Rojo #1190: $path pointing to another .project.json replaces instance instead of updating.
	-- When a project node's `$path` points to another `.project.json`, editing a script inside it caused Rojo
	-- to remove and re-add the instance instead of updating it in place. Umbilical must emit an update patch
	-- for the same instance id.
	local dir = `{WORK}/case1190`
	local projFile = `{dir}/default.project.json`
	local modFile = `{dir}/sub/Mod.luau`
	writeFile(
		projFile,
		'{"name":"NestedProjRefTest","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Sub":{"$path":"sub/sub.project.json"}}}}'
	)
	writeFile(
		`{dir}/sub/sub.project.json`,
		'{"name":"Ignored","tree":{"$className":"Folder","Mod":{"$path":"Mod.luau"}}}'
	)
	writeFile(modFile, "return 'initial'\n")

	local srv = startServe(projFile)
	local modBefore = findPath(srv.client.root, { "ReplicatedStorage", "Sub", "Mod" })
	local modId = if modBefore then modBefore.id else ""

	writeFile(modFile, "return 'edited'\n")
	local patch = srv.waitFor("patch", 5)
	srv.drainPatches()
	local modAfter = findPath(srv.client.root, { "ReplicatedStorage", "Sub", "Mod" })
	local synced, diff = inSync(srv.client, projFile)
	local inPlaceUpdate = patch ~= nil
		and #patch.removed == 0
		and #patch.added == 0
		and #patch.updated == 1
		and patch.updated[1].id == modId
	srv.stop()
	check(
		"#1190 $path to another .project.json updates instance id in place",
		modBefore ~= nil and modAfter ~= nil and modAfter.id == modId and inPlaceUpdate and synced,
		diff or (if patch then "patch=" .. serde.encode("json", patch) else "no patch")
	)
end

do
	-- Rojo #1300: Files created in new nested folders after serve starts are not synced.
	-- Rojo's file watcher missed files created inside newly created nested folders after `serve` started.
	-- Umbilical must sync them and match a fresh snapshot.
	local dir = `{WORK}/case1300`
	local projFile = `{dir}/default.project.json`
	writeFile(
		projFile,
		'{"name":"NewNestedTest","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"src"}}}}'
	)
	writeFile(`{dir}/src/Initial.luau`, "return 0\n")

	local srv = startServe(projFile)
	writeFile(`{dir}/src/A/B/C/Deep.luau`, "return 'deep'\n")
	local patch = srv.waitFor("patch", 5)
	srv.drainPatches()
	local deepNode = findPath(srv.client.root, { "ReplicatedStorage", "Src", "A", "B", "C", "Deep" })
	local synced, diff = inSync(srv.client, projFile)
	srv.stop()
	check(
		"#1300 files created inside new nested folders after serve starts are synced",
		patch ~= nil and deepNode ~= nil and deepNode.properties.Source == "return 'deep'\n" and synced,
		diff or "new nested file not synced"
	)
end

-- =============================================================================
-- Model files, file churn and size
-- =============================================================================

do
	-- Rojo #1235: `*.model.jsonc` files are not recognized. Umbilical reads them (comments and the `ClassName`
	-- spelling of the issue included) in builds and while serving.
	local dir = `{WORK}/case1235`
	local projFile = `{dir}/default.project.json`
	local modelFile = `{dir}/src/Part.model.jsonc`
	writeFile(
		projFile,
		'{"name":"ModelJsoncTest","tree":{"$className":"DataModel","Workspace":{"$className":"Workspace","Src":{"$path":"src"}}}}'
	)
	writeFile(
		modelFile,
		'{\n\t// I am a comment\n\t"ClassName": "Part",\n\t"Properties": { "Transparency": 0.5 }\n}\n'
	)
	local outFile = `{dir}/out.rbxl`
	local res = runCli({ "build", projFile, "-o", outFile })
	local buildOk = false
	local detail: string? = nil
	if res.ok then
		local place = roblox.deserializePlace(fs.readFile(outFile))
		local part = findInstancePath(place, { "Workspace", "Src", "Part" }) :: any
		buildOk = part ~= nil and part.ClassName == "Part" and math.abs(part.Transparency - 0.5) < 1e-4
		detail = if buildOk then nil else "Part.model.jsonc missing or wrong in the build"
	else
		detail = res.stdout .. res.stderr
	end

	local serveOk = false
	if buildOk then
		local srv = startServe(projFile)
		writeFile(
			modelFile,
			'{\n\t// edited\n\t"ClassName": "Part",\n\t"Properties": { "Transparency": 0.25 }\n}\n'
		)
		local patch = srv.waitFor("patch", 5)
		srv.drainPatches()
		local part = findPath(srv.client.root, { "Workspace", "Src", "Part" })
		local synced, diff = inSync(srv.client, projFile)
		serveOk = patch ~= nil and part ~= nil and part.properties.Transparency == 0.25 and synced
		detail = if serveOk then nil else (diff or "edit of Part.model.jsonc not synced")
		srv.stop()
	end
	check("#1235 .model.jsonc with comments in build and serve", buildOk and serveOk, detail)
end

do
	-- Rojo #1336 and #1357: attribute types rbx-dom cannot decode yet (TweenInfo 0x24, which StyleSheet tokens use;
	-- InstanceHandle 0x25). A build must keep the AttributesSerialize bytes unchanged through .rbxmx and .rbxm
	-- models, and read the `<?xml ...?>` declaration the issue's repro file starts with.
	local TWEEN_ATTRIBUTES =
		"AgAAAAsAAABBY2NlbnRDb2xvcgIFAAAAJFBpbmsLAAAATW90aW9uSG92ZXIkCtcjPAAAAAAAAAAAAwAAAAAAAAAA"
	-- One attribute, "Target", of type 0x25 with an 8-byte payload the build must not look into.
	local HANDLE_ATTRIBUTES = "AQAAAAYAAABUYXJnZXQlAQIDBAUGBwg="
	local dir = `{WORK}/case1336`
	local projFile = `{dir}/default.project.json`
	writeFile(
		projFile,
		'{"name":"OpaqueAttributes","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"src"}}}}'
	)
	writeFile(
		`{dir}/src/Theme.rbxmx`,
		`<?xml version='1.0' encoding='utf-8'?>\n<roblox version="4">\n  <Item class="StyleSheet" referent="RBX0">\n    <Properties>\n      <string name="Name">Theme</string>\n      <BinaryString name="AttributesSerialize">{TWEEN_ATTRIBUTES}</BinaryString>\n    </Properties>\n  </Item>\n</roblox>\n`
	)
	writeFile(
		`{dir}/src/Rig.rbxmx`,
		`<roblox version="4"><Item class="Model" referent="0"><Properties><string name="Name">Rig</string><BinaryString name="AttributesSerialize">{HANDLE_ATTRIBUTES}</BinaryString></Properties></Item></roblox>`
	)
	-- The same models as binary files, written by a build, then read back by a second project.
	local binDir = `{dir}/bin`
	local function buildModel(name: string): process.ExecResult
		local modelProject = `{dir}/{name}.project.json`
		writeFile(modelProject, `\{"name":"{name}","tree":\{"$path":"src/{name}.rbxmx"}}`)
		return runCli({ "build", modelProject, "-o", `{binDir}/{name}.rbxm` })
	end
	local themeBin = buildModel("Theme")
	local rigBin = buildModel("Rig")
	local binProj = `{dir}/binary.project.json`
	writeFile(
		binProj,
		'{"name":"OpaqueAttributesBinary","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"bin"}}}}'
	)
	local xmlOut = `{dir}/out.rbxlx`
	local binOut = `{dir}/binary.rbxlx`
	local res = runCli({ "build", projFile, "-o", xmlOut })
	local resBin = runCli({ "build", binProj, "-o", binOut })
	local detail: string? = nil
	local ok = false
	if not (themeBin.ok and rigBin.ok and res.ok and resBin.ok) then
		detail = themeBin.stderr
			.. rigBin.stderr
			.. res.stdout
			.. res.stderr
			.. resBin.stdout
			.. resBin.stderr
	else
		local xmlText = fs.readFile(xmlOut)
		local binText = fs.readFile(binOut)
		local missing = {}
		local outputs: { [string]: string } = { xml = xmlText, binary = binText }
		for label, text in outputs do
			for _, attributes in { TWEEN_ATTRIBUTES, HANDLE_ATTRIBUTES } do
				if not string.find(text, attributes, 1, true) then
					table.insert(missing, `{label} lost {string.sub(attributes, 1, 12)}...`)
				end
			end
		end
		ok = #missing == 0
		detail = if ok then nil else table.concat(missing, ", ")
	end
	check("#1336/#1357 TweenInfo and InstanceHandle attributes kept by builds", ok, detail)

	-- While serving, an instance whose attributes Lune cannot decode reaches Studio without any attribute (the
	-- string one included), because the plugin can only set attributes it can decode.
	local srv = startServe(projFile)
	local theme = findPath(srv.client.root, { "ReplicatedStorage", "Src", "Theme" })
	local attrs = if theme then theme.properties.Attributes else nil
	srv.stop()
	check(
		"#1336 serve keeps the decodable attributes of a StyleSheet with a TweenInfo token",
		type(attrs) == "table" and attrs.AccentColor == "$Pink",
		`Attributes={if attrs then serde.encode("json", attrs) else "nil"}`
	)
end

do
	-- Rojo #1324, #1346, #1377 and #1338: `serve` stops on its own when files vanish between the change event and
	-- the read (unwrap of NotFound, "cannot destroy the root instance"). Churn files, folders and a nested project
	-- for a few seconds; the server must answer throughout and end equal to a fresh snapshot.
	local dir = `{WORK}/case1324`
	local projFile = `{dir}/default.project.json`
	writeFile(
		projFile,
		[[{
	"name": "ChurnTest",
	"tree": {
		"$className": "DataModel",
		"ReplicatedStorage": {
			"$className": "ReplicatedStorage",
			"Src": { "$path": "src" },
			"Inner": { "$path": "inner/inner.project.json" }
		}
	}
}]]
	)
	writeFile(`{dir}/src/Keep.luau`, "return 'keep'\n")
	local innerProject = '{"name":"Inner","tree":{"$className":"Folder","Lib":{"$path":"lib"}}}'
	writeFile(`{dir}/inner/inner.project.json`, innerProject)
	writeFile(`{dir}/inner/lib/A.luau`, "return 'a'\n")

	local srv = startServe(projFile)
	local seed = 12345
	local function random(n: number): number
		seed = (seed * 1103515245 + 12345) % 2147483648
		return seed % n + 1
	end
	local names = { "Alpha", "Beta", "Gamma", "Delta" }
	local alive = true
	local churnStart = os.clock()
	local steps = 0
	while os.clock() - churnStart < 4 do
		steps += 1
		local folder = `{dir}/src/{names[random(#names)]}`
		local action = random(7)
		pcall(function()
			if action == 1 then
				writeFile(`{folder}/Sub{random(3)}/M{random(5)}.luau`, `return {steps}\n`)
			elseif action == 2 then
				if fs.isDir(folder) then
					fs.removeDir(folder)
				end
			elseif action == 3 then
				writeFile(`{folder}.luau`, `return {steps}\n`)
			elseif action == 4 then
				if fs.isFile(`{folder}.luau`) then
					fs.removeFile(`{folder}.luau`)
				end
			elseif action == 5 then
				local target = `{dir}/src/{names[random(#names)]}Moved`
				if fs.isDir(folder) and not fs.isDir(target) then
					fs.move(folder, target)
				end
			elseif action == 6 then
				-- The nested project vanishes for a moment, then comes back.
				if fs.isFile(`{dir}/inner/inner.project.json`) then
					fs.removeFile(`{dir}/inner/inner.project.json`)
				else
					writeFile(`{dir}/inner/inner.project.json`, innerProject)
				end
			else
				writeFile(`{folder}/init.meta.json`, `\{"attributes":\{"Step":{steps}}}`)
			end
		end)
		if steps % 10 == 0 and srv.status() == nil then
			alive = false
			break
		end
		task.wait(0.01)
	end
	-- Leave the project in a valid state, then let the server catch up.
	writeFile(`{dir}/inner/inner.project.json`, innerProject)
	srv.settle(1.5, 30)
	local st = srv.status()
	local synced, diff = inSync(srv.client, projFile)
	srv.stop()
	check(
		`#1324/#1346/#1377 serve survives {steps} random file changes in 4 s`,
		alive and st ~= nil and st.lastError == nil and synced,
		diff or `alive={alive}, status={st ~= nil}, lastError={if st then tostring(st.lastError) else "?"}`
	)
end

do
	-- Rojo #1136: Rojo crashes or freezes when a model of 10,000+ instances arrives while serving. Add one, change
	-- it and delete it; each step must reach the client quickly and leave it equal to a fresh snapshot.
	local dir = `{WORK}/case1136`
	local projFile = `{dir}/default.project.json`
	writeFile(
		projFile,
		'{"name":"LargeModelTest","tree":{"$className":"DataModel","Workspace":{"$className":"Workspace","Src":{"$path":"src"}}}}'
	)
	writeFile(`{dir}/src/Keep.luau`, "return 'keep'\n")

	local function writeMap(partName: string)
		local map = roblox.Instance.new("Model")
		map.Name = "Map"
		for i = 1, 100 do
			local group = roblox.Instance.new("Folder")
			group.Name = `Group{i}`
			for j = 1, 100 do
				local part = roblox.Instance.new("Part")
				part.Name = `{partName}{j}`
				(part :: any).Anchored = true
				part.Parent = group
			end
			group.Parent = map
		end
		fs.writeFile(`{dir}/src/Map.rbxm`, roblox.serializeModel({ map }))
	end

	local srv = startServe(projFile)
	local timings: { string } = {}
	local ok = true
	local function step(label: string, change: () -> (), expect: (Mirror?) -> boolean)
		local started = os.clock()
		change()
		local patch = srv.waitFor("patch", 60)
		local elapsed = os.clock() - started
		srv.settle(0.5, 30)
		local map = findPath(srv.client.root, { "Workspace", "Src", "Map" })
		-- Rojo freezes here; a slow CI runner still stays well under 20 s.
		local stepOk = patch ~= nil and elapsed < 20 and srv.status() ~= nil and expect(map)
		table.insert(timings, `{label} {math.floor(elapsed * 1000)} ms`)
		if not stepOk then
			ok = false
			table.insert(timings, `{label} FAILED`)
		end
	end
	step("add", function()
		writeMap("Part")
	end, function(map)
		local group = findChild(map, "Group100")
		return group ~= nil and #group.children == 100 and findChild(group, "Part100") ~= nil
	end)
	step("change", function()
		writeMap("Brick")
	end, function(map)
		local group = findChild(map, "Group100")
		return group ~= nil and findChild(group, "Brick100") ~= nil and findChild(group, "Part100") == nil
	end)
	local synced, diff = inSync(srv.client, projFile)
	step("delete", function()
		fs.removeFile(`{dir}/src/Map.rbxm`)
	end, function(map)
		return map == nil
	end)
	srv.stop()
	print(`     #1136 timings: {table.concat(timings, ", ")}`)
	check("#1136 a 10,000-instance model added, changed and deleted while serving", ok and synced, diff)
end

if failures > 0 then
	print(`ROJOBUGS FAILED: {failures} check(s)`)
	process.exit(1)
end
print(`ROJOBUGS OK ({expectedFailureCount} expected failure(s))`)
process.exit(0)
