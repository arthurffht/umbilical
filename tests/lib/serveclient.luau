--!strict
-- A Lune client for `umbilical serve` that mirrors the served tree from sync and patch messages (docs/reference/protocol.md),
-- and compares it with a fresh snapshot of the project. Used by tests/rojobugs.luau and tests/soak.luau.

local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local snapshotLib = require("../../src/lib/snapshot")
local tree = require("../../src/lib/tree")
local values = require("../../src/lib/values")
local vfsLib = require("../../src/lib/vfs")
local wire = require("../../src/lib/wire")

type Snapshot = snapshotLib.Snapshot

local NO_TRAY = { env = { UMBILICAL_NO_TRAY = "1" } }

local serveclient = {}

-- Free port picker seeded from time and checkout path so parallel worktrees never collide.
local portCounter = 0
function serveclient.pickFreePort(salt: string): number
	portCounter += 1
	local seed = os.time() * 997 + math.floor((os.clock() % 1000) * 1000) + portCounter * 37
	for i = 1, #salt do
		seed = (seed * 31 + string.byte(salt, i)) % 1000003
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
	error("could not find a free port")
end

export type Mirror = {
	id: string,
	name: string,
	className: string,
	properties: { [string]: any },
	children: { Mirror },
	parent: Mirror?,
}

export type Client = {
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

function serveclient.inSync(client: Client, projectFile: string): (boolean, string?)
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

function serveclient.findChild(parent: Mirror?, name: string): Mirror?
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

function serveclient.findPath(root: Mirror?, path: { string }): Mirror?
	local cur: Mirror? = root
	for _, name in path do
		cur = serveclient.findChild(cur, name)
		if not cur then
			return nil
		end
	end
	return cur
end

export type ServeSession = {
	port: number,
	projectFile: string,
	client: Client,
	status: () -> any?,
	waitFor: (kind: string, timeout: number) -> (any?, number),
	drainPatches: (settleSeconds: number?) -> (),
	settle: (quietSeconds: number, maxSeconds: number) -> number,
	stop: () -> boolean,
}

function serveclient.requestStop(port: number)
	local request: net.FetchParams = {
		url = `http://127.0.0.1:{port}/stop`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = "{}",
	}
	pcall(net.request, request)
end

export type StartOptions = {
	-- The umbilical executable to test; nil runs `lune run src/main.luau` from the repository root.
	exe: string?,
	-- Mixed into the port choice, so parallel checkouts pick different ports (use the work folder).
	salt: string,
	-- The client name in the hello message.
	client: string,
}

-- Starts `serve` on a free port with a Lune client that mirrors the tree, and waits for the first sync.
function serveclient.start(projectFile: string, options: StartOptions): ServeSession
	local EXE = options.exe
	local port = serveclient.pickFreePort(options.salt)
	local args = { "serve", projectFile, "--port", tostring(port), "--no-sourcemap" }
	local server = if EXE
		then process.create(EXE, args, NO_TRAY)
		else process.create("lune", { "run", "src/main.luau", table.unpack(args) }, NO_TRAY)

	-- The server's last output, shown when it fails to start.
	local output = ""
	local function drainStream(stream: typeof(server.stdout))
		task.spawn(function()
			while true do
				local chunk = stream:read()
				if chunk == nil or chunk == "" then
					break
				end
				output = string.sub(output .. chunk, -4000)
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
			serveclient.requestStop(port)
			server:kill()
			error(`server did not start for {projectFile}; its output:\n{output}`)
		end
		task.wait(0.03)
	end

	local socket = net.socket(`ws://127.0.0.1:{port}`)
	local client: Client = { socket = socket, queue = {}, byId = {}, root = nil, mount = nil, revision = 0 }
	socket:send(serde.encode("json", {
		type = "hello",
		protocol = 1,
		client = options.client,
		placeId = 0,
		placeName = options.client,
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
		serveclient.requestStop(port)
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

return serveclient
