--!strict
-- `umbilical serve`: keeps Studio in sync with the files. Snapshot the project, watch its files, and on every
-- batch of changes snapshot it again and send clients the difference (docs/protocol.md). Rebuilding the whole
-- snapshot is cheap (Subframe: about 40 ms) and makes branch switches, deleted folders and edits to project or
-- meta files ordinary diffs.

local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local pathLib = require("./lib/path")
local projectLib = require("./lib/project")
local snapshotLib = require("./lib/snapshot")
local tree = require("./lib/tree")
local watcher = require("./lib/watcher")

type Snapshot = snapshotLib.Snapshot

local serve = {}

serve.PROTOCOL = 1
serve.DEFAULT_PORT = 34873
-- Studio refuses to set a Source this long or longer.
local MAX_SOURCE = 200000
-- Wait this long without new events before snapshotting, but never longer than MAX_DELAY after the first one.
local QUIET = 0.03
local MAX_DELAY = 0.3

export type Options = {
	port: number?,
	version: string,
	-- Called with every line the server logs (default: print).
	log: ((string) -> ())?,
}

type Client = {
	id: number,
	socket: net.WebSocket,
	ready: boolean,
	placeId: number?,
	placeName: string?,
	client: string?,
	ackedRevision: number,
	errors: { string },
}

local function relevantSet(root: Snapshot, project: projectLib.Project): { [string]: boolean }
	local set: { [string]: boolean } = {}
	local function visit(node: Snapshot)
		for _, filePath in node.relevantPaths do
			set[string.lower(filePath)] = true
		end
		for _, child in node.children do
			visit(child)
		end
	end
	visit(root)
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
	return set
end

-- Folders to watch: the project folder, plus the folders of relevant paths outside it.
local function watchRoots(set: { [string]: boolean }, project: projectLib.Project): { string }
	local roots = { project.folder }
	local folderLower = string.lower(project.folder)
	for filePath in set do
		if pathLib.stripPrefix(filePath, folderLower) == nil then
			local folder = pathLib.parent(filePath)
			local covered = false
			for _, root in roots do
				if pathLib.stripPrefix(folder, string.lower(root)) ~= nil then
					covered = true
					break
				end
			end
			if not covered and folder ~= "." then
				table.insert(roots, folder)
			end
		end
	end
	return roots
end

local function longSources(root: Snapshot, prefix: string, out: { string })
	local source = root.properties.Source
	if type(source) == "string" and #source >= MAX_SOURCE then
		table.insert(
			out,
			`{prefix}: Source is {#source} characters; Studio refuses {MAX_SOURCE} or more, so it will not sync`
		)
	end
	for _, child in root.children do
		longSources(child, `{prefix}.{child.name}`, out)
	end
end

function serve.run(projectPath: string, options: Options)
	local log: (string) -> () = options.log or function(line: string)
		print(line)
	end
	local started = os.clock()
	local root, project = snapshotLib.fromProject(projectPath)
	if root.className ~= "DataModel" then
		error(`serve needs a project whose tree is a DataModel (this one is a {root.className})`, 0)
	end
	local served = tree.new(root)
	local revision = 1
	local lastError: string? = nil
	local warnings: { string } = {}
	-- Properties changed in the files that a plugin cannot set: Studio keeps the old value until the place is rebuilt.
	local rebuildNeeded: { string } = {}
	longSources(root, "game", warnings)
	for _, warning in warnings do
		log("warning: " .. warning)
	end
	local relevant = relevantSet(root, project)
	local roots = watchRoots(relevant, project)

	local clients: { Client } = {}
	local nextClient = 0
	local port = options.port or project.servePort or serve.DEFAULT_PORT

	local function send(client: Client, message: string)
		local ok, err = pcall(function()
			client.socket:send(message)
		end)
		if not ok then
			log(`client {client.id}: send failed: {err}`)
		end
	end

	local function broadcast(message: { [string]: any })
		local encoded = serde.encode("json", message)
		for _, client in clients do
			if client.ready then
				send(client, encoded)
			end
		end
	end

	local function syncMessage(): string
		return serde.encode(
			"json",
			{ type = "sync", revision = revision, root = tree.encodeNode(served, served.root) }
		)
	end

	local function status(): { [string]: any }
		local list = {}
		for _, client in clients do
			table.insert(list, {
				id = client.id,
				client = client.client,
				placeId = client.placeId,
				placeName = client.placeName,
				ackedRevision = client.ackedRevision,
				inSync = client.ackedRevision == revision and #client.errors == 0,
				errors = client.errors,
			})
		end
		return {
			server = `umbilical {options.version}`,
			protocol = serve.PROTOCOL,
			project = project.name,
			projectFile = project.filePath,
			port = port,
			revision = revision,
			instances = snapshotLib.count(served.root),
			watching = roots,
			clients = list,
			lastError = lastError,
			warnings = warnings,
			rebuildNeeded = rebuildNeeded,
		}
	end

	local function placeAllowed(placeId: number?): string?
		if project.servePlaceIds and #project.servePlaceIds > 0 then
			if not placeId or not table.find(project.servePlaceIds, placeId) then
				return `place {placeId} is not in servePlaceIds of {project.name}`
			end
		end
		if project.blockedPlaceIds and placeId and table.find(project.blockedPlaceIds, placeId) then
			return `place {placeId} is in blockedPlaceIds of {project.name}`
		end
		return nil
	end

	local function session(socket: net.WebSocket)
		nextClient += 1
		local client: Client = {
			id = nextClient,
			socket = socket,
			ready = false,
			ackedRevision = 0,
			errors = {},
		}
		local first = socket:next()
		local ok, hello = pcall(serde.decode, "json" :: "json", first or "")
		if not ok or type(hello) ~= "table" or hello.type ~= "hello" then
			socket:send(serde.encode("json", { type = "refused", reason = "expected a hello message" }))
			socket:close(1002)
			return
		end
		if hello.protocol ~= serve.PROTOCOL then
			socket:send(serde.encode("json", {
				type = "refused",
				reason = `protocol {hello.protocol} is not supported; this server speaks {serve.PROTOCOL}: update the plugin or Umbilical`,
			}))
			socket:close(1002)
			return
		end
		client.placeId = hello.placeId
		client.placeName = hello.placeName
		client.client = hello.client
		local refusal = placeAllowed(hello.placeId)
		if refusal then
			socket:send(serde.encode("json", { type = "refused", reason = refusal }))
			socket:close(1008)
			log(`refused a client: {refusal}`)
			return
		end

		table.insert(clients, client)
		log(`client {client.id} connected ({client.client or "?"}, place {client.placeId or "?"})`)
		local welcome = serde.encode("json", {
			type = "welcome",
			protocol = serve.PROTOCOL,
			server = `umbilical {options.version}`,
			project = project.name,
			clientId = client.id,
		})
		-- Encoded and marked ready before any yield, so no patch can fall between the sync and the next one.
		local sync = syncMessage()
		client.ready = true
		send(client, welcome)
		send(client, sync)
		if lastError then
			send(client, serde.encode("json", { type = "error", message = lastError }))
		end

		while true do
			local raw = socket:next()
			if raw == nil then
				break
			end
			local decoded, message = pcall(serde.decode, "json" :: "json", raw)
			if decoded and type(message) == "table" and message.type == "ack" then
				client.ackedRevision = tonumber(message.revision) or client.ackedRevision
				client.errors = if type(message.errors) == "table" then message.errors else {}
				for _, err in client.errors do
					log(`client {client.id} could not apply revision {client.ackedRevision}: {err}`)
				end
			end
		end
		local index = table.find(clients, client)
		if index then
			table.remove(clients, index)
		end
		log(`client {client.id} disconnected`)
	end

	-- Changes: collect relevant events, then resnapshot once things are quiet.
	local dirtySince: number? = nil
	local lastEvent = 0
	local function onEvent(event: watcher.Event)
		if event.kind == "Stopped" then
			log("error: the file watcher stopped")
			process.exit(1)
		end
		local lower = string.lower(event.path)
		if
			event.kind == "Overflow"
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
	watcher.start(roots, onEvent)

	-- Changes made while the watcher was starting: one snapshot as soon as it runs (an empty diff sends nothing).
	dirtySince = os.clock()
	lastEvent = dirtySince :: number

	local okServe, handle = pcall(net.serve, port, {
		address = "http://127.0.0.1",
		handleRequest = function(request)
			if request.method == "GET" and (request.path == "/" or request.path == "/status") then
				return {
					status = 200,
					headers = { ["content-type"] = "application/json" },
					body = serde.encode("json", status(), true),
				}
			elseif request.method == "POST" and request.path == "/stop" then
				-- Lets a script or an agent stop a server it did not start (a Rokit shim's kill does not reach it).
				log("stopped by POST /stop")
				task.delay(0.1, process.exit, 0)
				return {
					status = 200,
					headers = { ["content-type"] = "application/json" },
					body = '{"stopping":true}',
				}
			end
			return { status = 404, headers = { ["content-type"] = "text/plain" }, body = "not found" }
		end,
		handleWebSocket = function(socket)
			local okSession, err = pcall(function()
				session(socket)
			end)
			if not okSession then
				log(`client session error: {err}`)
			end
		end,
	})
	if not okServe then
		error(`cannot listen on 127.0.0.1:{port} ({handle}); is another umbilical serve running?`, 0)
	end

	log(
		string.format(
			"serving %s on ws://127.0.0.1:%d: %d instances, ready in %.0f ms (Ctrl+C to stop)",
			project.name,
			port,
			snapshotLib.count(root),
			(os.clock() - started) * 1000
		)
	)

	local function resnapshot(since: number)
		local snapStart = os.clock()
		local ok, newRoot = pcall(function()
			return (snapshotLib.fromProject(projectPath))
		end)
		if not ok then
			local message = tostring(newRoot)
			if message ~= lastError then
				log("error: " .. message)
				broadcast({ type = "error", message = message })
			end
			lastError = message
			return
		end
		if lastError then
			log("fixed: the project builds again")
			lastError = nil
		end
		local newWarnings: { string } = {}
		longSources(newRoot, "game", newWarnings)
		for _, warning in newWarnings do
			if not table.find(warnings, warning) then
				log("warning: " .. warning)
			end
		end
		warnings = newWarnings
		local patch = tree.update(served, newRoot)
		local _, newProject = pcall(projectLib.load, projectPath, nil)
		relevant = relevantSet(newRoot, if type(newProject) == "table" then newProject else project)
		local unsyncable: { string } = if patch then patch.unsyncable else {}
		for _, property in unsyncable do
			if not table.find(rebuildNeeded, property) then
				table.insert(rebuildNeeded, property)
				log(
					`warning: {property} changed, but Studio does not let plugins set it: rebuild the place to apply it`
				)
			end
		end
		if patch and tree.isEmpty(patch) then
			return
		end
		revision += 1
		if patch then
			broadcast({
				type = "patch",
				revision = revision,
				removed = patch.removed,
				added = patch.added,
				updated = patch.updated,
			})
			log(
				string.format(
					"revision %d: %d updated, %d added, %d removed (snapshot %.0f ms, %.0f ms after the first change)",
					revision,
					#patch.updated,
					#patch.added,
					#patch.removed,
					(os.clock() - snapStart) * 1000,
					(os.clock() - since) * 1000
				)
			)
		else
			local sync = syncMessage()
			for _, client in clients do
				if client.ready then
					send(client, sync)
				end
			end
			log(`revision {revision}: the root changed, full sync sent`)
		end
	end

	while true do
		task.wait(0.01)
		local since = dirtySince
		if since then
			local now = os.clock()
			if now - lastEvent >= QUIET or now - since >= MAX_DELAY then
				dirtySince = nil
				resnapshot(since)
			end
		end
	end
end

return serve
