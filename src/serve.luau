--!strict
-- `umbilical serve`: keeps Studio in sync with the files. Snapshot the project, watch its files, and on every
-- batch of changes snapshot it again and send clients the difference (docs/protocol.md). Rebuilding the whole
-- snapshot is cheap (Subframe: about 40 ms) and makes branch switches, deleted folders and edits to project or
-- meta files ordinary diffs.

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local incremental = require("./lib/incremental")
local pathLib = require("./lib/path")
local projectLib = require("./lib/project")
local snapshotLib = require("./lib/snapshot")
local sourcemapLib = require("./lib/sourcemap")
local tree = require("./lib/tree")
local vfsLib = require("./lib/vfs")
local watcher = require("./lib/watcher")

type Snapshot = snapshotLib.Snapshot

local serve = {}

serve.PROTOCOL = 1
serve.DEFAULT_PORT = 34873
-- Maximum Studio log entries retained in memory for /logs and MCP.
local MAX_LOGS = 2000

export type Options = {
	port: number?,
	version: string,
	-- Called with every line the server logs (default: print).
	log: ((string) -> ())?,
	sourcemapPath: string?,
	noSourcemap: boolean?,
}

type Client = {
	id: number,
	socket: net.WebSocket,
	ready: boolean,
	placeId: number?,
	placeName: string?,
	client: string?,
	capabilities: { [string]: boolean },
	ackedRevision: number,
	errors: { string },
}

type LogEntry = {
	seq: number,
	clientId: number,
	time: number,
	level: string,
	message: string,
}

type PendingRequest = {
	clientId: number,
	done: boolean,
	ok: boolean,
	result: any,
	err: string?,
}

local function mountTarget(root: Snapshot): string
	return if root.className == "DataModel" then "game" else "ServerStorage"
end

local function hasMetaEvent(events: { watcher.Event }): boolean
	for _, ev in events do
		local lower = string.lower(ev.path)
		if string.sub(lower, -10) == ".meta.json" or string.sub(lower, -11) == ".meta.jsonc" then
			return true
		end
	end
	return false
end

function serve.run(projectPath: string, options: Options)
	local log: (string) -> () = options.log or function(line: string)
		print(line)
	end
	local started = os.clock()
	local incState, files = incremental.init(projectPath)
	local root = incState.root
	local project = incState.project
	local served = tree.new(root)
	local revision = 1
	local lastError: string? = nil
	local warnings: { string } = incremental.warnings(incState)
	-- Properties changed in the files that a plugin cannot set: Studio keeps the old value until the place is rebuilt.
	local rebuildNeeded: { string } = {}
	for _, warning in warnings do
		log("warning: " .. warning)
	end

	local sourcemapPath: string? = if options.noSourcemap
		then nil
		else options.sourcemapPath or pathLib.join(project.folder, "sourcemap.json")
	local lastSourcemap: string? = if sourcemapPath and fs.isFile(sourcemapPath)
		then fs.readFile(sourcemapPath)
		else nil
	local function writeSourcemap(
		snap: Snapshot,
		proj: projectLib.Project,
		snapFiles: vfsLib.Vfs,
		smCache: sourcemapLib.NodeCache
	)
		if not sourcemapPath then
			return
		end
		local encoded = sourcemapLib.encodeIncremental(
			snap,
			proj.folder,
			{ includeNonScripts = true, absolute = false },
			snapFiles,
			smCache
		)
		if encoded ~= lastSourcemap then
			local parent = pathLib.parent(sourcemapPath)
			if parent ~= "." and not fs.isDir(parent) then
				fs.writeDir(parent)
			end
			fs.writeFile(sourcemapPath, encoded)
			lastSourcemap = encoded
		end
	end
	writeSourcemap(root, project, files, incState.smCache)

	local relevant = incState.relevant
	local roots = watcher.watchRoots(relevant, project.folder)

	local clients: { Client } = {}
	local nextClient = 0
	local port = options.port or project.servePort or serve.DEFAULT_PORT

	-- Ring buffer of Studio logs streamed by connected plugins.
	local logBuffer: { LogEntry } = {}
	local logSeq = 0

	-- In-flight RPC requests to connected plugins (tree, eval, playtest).
	local pending: { [string]: PendingRequest } = {}
	local nextRequest = 0

	local function appendLogs(clientId: number, entries: { any })
		local now = os.time()
		for _, item in entries do
			if type(item) == "table" and type(item.message) == "string" then
				logSeq += 1
				local level = if type(item.level) == "string" then string.lower(item.level) else "output"
				local entry: LogEntry = {
					seq = logSeq,
					clientId = clientId,
					time = if type(item.time) == "number" then item.time else now,
					level = level,
					message = item.message,
				}
				table.insert(logBuffer, entry)
			end
		end
		if #logBuffer > MAX_LOGS then
			local excess = #logBuffer - MAX_LOGS
			local trimmed: { LogEntry } = {}
			table.move(logBuffer, excess + 1, #logBuffer, 1, trimmed)
			logBuffer = trimmed
		end
	end

	local function queryLogs(
		since: number,
		levels: { [string]: boolean }?,
		contains: string?,
		limit: number,
		clientId: number?
	): { LogEntry }
		local needle = if contains and contains ~= "" then string.lower(contains) else nil
		local matched: { LogEntry } = {}
		for _, entry in logBuffer do
			if entry.seq <= since then
				continue
			end
			if clientId ~= nil and entry.clientId ~= clientId then
				continue
			end
			if levels and not levels[entry.level] then
				continue
			end
			if needle and not string.find(string.lower(entry.message), needle, 1, true) then
				continue
			end
			table.insert(matched, entry)
		end
		if #matched > limit then
			local out: { LogEntry } = {}
			table.move(matched, #matched - limit + 1, #matched, 1, out)
			return out
		end
		return matched
	end

	local function disconnectClient(client: Client)
		client.ready = false
		local index = table.find(clients, client)
		if index then
			table.remove(clients, index)
		end
		local failedPending = false
		for _, entry in pending do
			if entry.clientId == client.id and not entry.done then
				entry.ok = false
				entry.err = "Studio client disconnected"
				entry.done = true
				failedPending = true
			end
		end
		if index or failedPending then
			log(`client {client.id} disconnected`)
		end
	end

	local function pruneClosedClients()
		for i = #clients, 1, -1 do
			if clients[i].socket.closeCode ~= nil then
				disconnectClient(clients[i])
			end
		end
	end

	local function send(client: Client, message: string): boolean
		if client.socket.closeCode ~= nil then
			disconnectClient(client)
			return false
		end
		local ok, err = pcall(function()
			client.socket:send(message)
		end)
		if not ok then
			log(`client {client.id}: send failed: {err}`)
			disconnectClient(client)
			return false
		end
		return true
	end

	local function pickClient(clientId: number?, capability: string?): (Client?, string?)
		pruneClosedClients()
		if clientId ~= nil then
			for _, client in clients do
				if client.id == clientId and client.ready then
					if capability and not client.capabilities[capability] then
						return nil,
							`Studio client {clientId} ({client.client or "?"}) does not support '{capability}'; run \`umbilical plugin install\` and restart Studio`
					end
					return client, nil
				end
			end
			return nil, `Studio client {clientId} is not connected`
		end
		local anyReady: Client? = nil
		for i = #clients, 1, -1 do
			if clients[i].ready then
				anyReady = anyReady or clients[i]
				if not capability or clients[i].capabilities[capability] then
					return clients[i], nil
				end
			end
		end
		if anyReady and capability then
			return nil,
				`connected Studio client ({anyReady.client or "?"}) does not support '{capability}'; run \`umbilical plugin install\` and restart Studio`
		end
		return nil, "no Studio client is connected to umbilical serve"
	end

	local function rpc(
		action: string,
		params: { [string]: any },
		timeoutSeconds: number,
		clientId: number?
	): (boolean, any, string?)
		while true do
			local client, clientErr = pickClient(clientId, "rpc")
			if not client then
				return false, nil, clientErr
			end
			nextRequest += 1
			local id = "req-" .. tostring(nextRequest)
			local entry: PendingRequest = {
				clientId = client.id,
				done = false,
				ok = false,
				result = nil,
				err = nil,
			}
			pending[id] = entry
			local sent = send(
				client,
				serde.encode("json", {
					type = "request",
					id = id,
					action = action,
					params = params,
				})
			)
			if not sent then
				pending[id] = nil
				if clientId == nil then
					continue
				end
				return false, nil, `failed to send {action} request to Studio client {client.id}`
			end
			local startedWait = os.clock()
			while not entry.done and os.clock() - startedWait < timeoutSeconds do
				if client.socket.closeCode ~= nil then
					disconnectClient(client)
					break
				end
				task.wait(0.01)
			end
			pending[id] = nil
			if not entry.done then
				return false, nil, `{action} timed out after {timeoutSeconds} s`
			end
			return entry.ok, entry.result, entry.err
		end
	end

	local function broadcast(message: { [string]: any })
		local encoded = serde.encode("json", message)
		for _, client in table.clone(clients) do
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
		pruneClosedClients()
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
			mount = mountTarget(served.root),
			port = port,
			revision = revision,
			instances = snapshotLib.count(served.root),
			watching = roots,
			clients = list,
			lastError = lastError,
			warnings = warnings,
			rebuildNeeded = rebuildNeeded,
			logsCount = #logBuffer,
			lastLogSeq = logSeq,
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
			capabilities = {},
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
		if type(hello.capabilities) == "table" then
			for _, cap in hello.capabilities do
				if type(cap) == "string" then
					client.capabilities[cap] = true
				end
			end
		end
		local refusal = placeAllowed(hello.placeId)
		if refusal then
			socket:send(serde.encode("json", { type = "refused", reason = refusal }))
			socket:close(1008)
			log(`refused a client: {refusal}`)
			return
		end

		table.insert(clients, client)
		log(`client {client.id} connected ({client.client or "?"}, place {client.placeId or "?"})`)
		local okLoop: boolean, loopErr: any = pcall(function(): any
			local welcome = serde.encode("json", {
				type = "welcome",
				protocol = serve.PROTOCOL,
				server = `umbilical {options.version}`,
				project = project.name,
				clientId = client.id,
				mount = mountTarget(served.root),
			})
			-- Encoded and marked ready before any yield, so no patch can fall between the sync and the next one.
			local sync = syncMessage()
			client.ready = true
			if not send(client, welcome) or not send(client, sync) then
				return nil
			end
			if
				lastError and not send(client, serde.encode("json", { type = "error", message = lastError }))
			then
				return nil
			end

			while true do
				local raw = socket:next()
				if raw == nil then
					break
				end
				local decoded, message = pcall(serde.decode, "json" :: "json", raw)
				if decoded and type(message) == "table" then
					if message.type == "ack" then
						client.ackedRevision = tonumber(message.revision) or client.ackedRevision
						client.errors = if type(message.errors) == "table" then message.errors else {}
						for _, err in client.errors do
							log(`client {client.id} could not apply revision {client.ackedRevision}: {err}`)
						end
					elseif message.type == "logs" and type(message.entries) == "table" then
						appendLogs(client.id, message.entries)
					elseif message.type == "response" and type(message.id) == "string" then
						local entry = pending[message.id]
						if entry and entry.clientId == client.id then
							entry.ok = message.ok == true
							entry.result = message.result
							entry.err = if type(message.error) == "string" then message.error else nil
							entry.done = true
						end
					end
				end
			end
			return nil
		end)
		if not okLoop then
			log(`client {client.id}: session error: {loopErr}`)
		end
		disconnectClient(client)
	end

	-- Changes: collect relevant events, then incrementally resnapshot touched subtrees once things are quiet.
	local QUIET = 0.03
	local MAX_DELAY = 0.3
	local ignorePaths: { [string]: boolean }? = if sourcemapPath
		then { [string.lower(sourcemapPath)] = true }
		else nil
	local dirtySince: number? = nil
	local lastEvent = 0
	local busy = false
	local running = true
	local batchEvents: { watcher.Event } = {}
	local watchHandle: watcher.Watcher? = nil
	local stopFile = process.env.UMBILICAL_STOP_FILE
	local watchStopFile = type(stopFile) == "string" and stopFile ~= ""

	local function onWatchEvent(event: watcher.Event)
		if event.kind == "Stopped" then
			log("error: the file watcher stopped")
			process.exit(1)
			return
		end
		local lower = string.lower(event.path)
		if ignorePaths and ignorePaths[lower] then
			return
		end
		if
			event.kind == "Overflow"
			or relevant[lower]
			or relevant[pathLib.parent(lower)]
			or projectLib.isProjectFile(lower)
		then
			table.insert(batchEvents, event)
			lastEvent = os.clock()
			if not dirtySince then
				dirtySince = lastEvent
			end
		end
	end

	local watchSession = {
		start = function()
			watchHandle = watcher.start(roots, onWatchEvent)
		end,
		stop = function()
			running = false
			if watchHandle then
				watchHandle.stop()
				watchHandle = nil
			end
		end,
		isBusy = function(): boolean
			return dirtySince ~= nil or busy
		end,
	}
	watchSession.start()

	local function jsonResponse(code: number, payload: { [string]: any }): net.ServeResponse
		return {
			status = code,
			headers = { ["content-type"] = "application/json" },
			body = serde.encode("json", payload, true),
		}
	end

	local function decodeBody(body: string): ({ [string]: any }?, string?)
		if body == "" then
			return {}, nil
		end
		local ok, decoded = pcall(serde.decode, "json" :: "json", body)
		if not ok or type(decoded) ~= "table" then
			return nil, "invalid JSON request body"
		end
		return decoded, nil
	end

	local serveHandle: net.ServeHandle? = nil
	local okServe, handle = pcall(net.serve, port, {
		address = "http://127.0.0.1",
		handleRequest = function(request)
			if request.method == "GET" and (request.path == "/" or request.path == "/status") then
				return jsonResponse(200, status())
			elseif request.method == "POST" and request.path == "/stop" then
				-- Lets a script or an agent stop a server it did not start (a Rokit shim's kill does not reach it).
				log("stopped by POST /stop")
				watchSession.stop()
				task.delay(0.1, function()
					if serveHandle then
						pcall(function()
							serveHandle:stop()
						end)
					end
					process.exit(0)
				end)
				return {
					status = 200,
					headers = { ["content-type"] = "application/json" },
					body = '{"stopping":true}',
				}
			elseif request.method == "GET" and request.path == "/logs" then
				local q: { [string]: string? } = request.query or {}
				local since = tonumber(q.since) or 0
				local limit = math.clamp(tonumber(q.limit) or 200, 1, MAX_LOGS)
				local clientId = tonumber(q.clientId)
				local levels: { [string]: boolean }? = nil
				if type(q.level) == "string" and q.level ~= "" then
					local set: { [string]: boolean } = {}
					for part in string.gmatch(q.level, "[^,%s]+") do
						set[string.lower(part)] = true
					end
					levels = set
				end
				local entries = queryLogs(since, levels, q.contains, limit, clientId)
				return jsonResponse(200, {
					seq = logSeq,
					total = #logBuffer,
					entries = entries,
				})
			elseif request.method == "POST" and request.path == "/logs/clear" then
				logBuffer = {}
				return jsonResponse(200, { cleared = true, seq = logSeq })
			elseif request.method == "POST" and request.path == "/sync/wait" then
				local payload, bodyErr = decodeBody(request.body)
				if not payload then
					return jsonResponse(400, { ok = false, error = bodyErr })
				end
				local timeout = math.clamp(tonumber(payload.timeout) or 15, 0.1, 120)
				local targetClientId = tonumber(payload.clientId)
				local startedWait = os.clock()
				while os.clock() - startedWait < timeout do
					if not watchSession.isBusy() then
						local client = pickClient(targetClientId)
						if client and client.ackedRevision >= revision then
							return jsonResponse(200, { ok = true, status = status() })
						end
					end
					task.wait(0.02)
				end
				return jsonResponse(504, {
					ok = false,
					error = `Studio did not sync within {timeout} s`,
					status = status(),
				})
			elseif request.method == "POST" and request.path == "/tree" then
				local payload, bodyErr = decodeBody(request.body)
				if not payload then
					return jsonResponse(400, { ok = false, error = bodyErr })
				end
				local timeout = math.clamp(tonumber(payload.timeout) or 15, 1, 60)
				local okRpc, result, errRpc = rpc("tree", {
					path = payload.path,
					depth = payload.depth,
					maxNodes = payload.maxNodes,
					includeProperties = payload.includeProperties,
				}, timeout, tonumber(payload.clientId))
				if not okRpc then
					return jsonResponse(502, { ok = false, error = errRpc or "tree request failed" })
				end
				return jsonResponse(200, { ok = true, tree = result })
			elseif request.method == "POST" and request.path == "/eval" then
				local payload, bodyErr = decodeBody(request.body)
				if not payload then
					return jsonResponse(400, { ok = false, error = bodyErr })
				end
				if type(payload.code) ~= "string" then
					return jsonResponse(400, { ok = false, error = "eval requires a string 'code' field" })
				end
				local timeout = math.clamp(tonumber(payload.timeout) or 30, 1, 600)
				local okRpc, result, errRpc =
					rpc("eval", { code = payload.code }, timeout, tonumber(payload.clientId))
				if not okRpc then
					return jsonResponse(502, { ok = false, error = errRpc or "eval failed", result = result })
				end
				return jsonResponse(200, { ok = true, result = result })
			elseif request.method == "POST" and request.path == "/playtest" then
				local payload, bodyErr = decodeBody(request.body)
				if not payload then
					return jsonResponse(400, { ok = false, error = bodyErr })
				end
				local timeout = math.clamp(tonumber(payload.timeout) or 180, 5, 600)
				local seqBefore = logSeq
				local okRpc, result, errRpc = rpc("playtest", {
					args = payload.args,
					retries = payload.retries,
				}, timeout, tonumber(payload.clientId))
				-- Brief settle for trailing log flush from the plugin.
				task.wait(0.15)
				local playLogs = queryLogs(seqBefore, nil, nil, 500, tonumber(payload.clientId))
				if not okRpc then
					return jsonResponse(502, {
						ok = false,
						error = errRpc or "playtest failed",
						result = result,
						logs = playLogs,
					})
				end
				return jsonResponse(200, { ok = true, result = result, logs = playLogs })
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
		watchSession.stop()
		error(`cannot listen on 127.0.0.1:{port} ({handle}); is another umbilical serve running?`, 0)
	end
	serveHandle = handle

	log(
		string.format(
			"serving %s on ws://127.0.0.1:%d: %d instances, ready in %.0f ms (Ctrl+C to stop)",
			project.name,
			port,
			snapshotLib.count(root),
			(os.clock() - started) * 1000
		)
	)

	local function resnapshot(since: number, events: { watcher.Event })
		local snapStart = os.clock()
		local ok, changedOrErr, newRoot, newProject, snapFiles, didFull =
			pcall(incremental.applyEvents, incState, events)
		if not ok then
			local message = tostring(changedOrErr)
			if message ~= lastError then
				log("error: " .. message)
				broadcast({ type = "error", message = message })
			end
			lastError = message
			return
		end
		if not changedOrErr then
			return
		end
		if lastError then
			log("fixed: the project builds again")
			lastError = nil
		end
		local activeProject = if type(newProject) == "table" then newProject else project
		project = activeProject
		local newWarnings = incremental.warnings(incState)
		for _, warning in newWarnings do
			if not table.find(warnings, warning) then
				log("warning: " .. warning)
			end
		end
		warnings = newWarnings
		local patch = tree.update(served, newRoot)
		relevant = incState.relevant
		if didFull or patch == nil or #patch.added > 0 or #patch.removed > 0 or hasMetaEvent(events) then
			writeSourcemap(newRoot, activeProject, snapFiles, incState.smCache)
		end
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
			for _, client in table.clone(clients) do
				if client.ready then
					send(client, sync)
				end
			end
			log(`revision {revision}: the root changed, full sync sent`)
		end
	end

	while running do
		task.wait(0.01)
		if watchStopFile and not fs.isFile(stopFile :: string) then
			watchSession.stop()
			break
		end
		local since = dirtySince
		if since then
			local now = os.clock()
			if now - lastEvent >= QUIET or now - since >= MAX_DELAY then
				dirtySince = nil
				local events = batchEvents
				batchEvents = {}
				busy = true
				resnapshot(since, events)
				busy = false
			end
		end
	end
end

return serve
