--!strict
-- Umbilical Studio plugin: keeps the open place in sync with `umbilical serve`, streams Output logs, and handles
-- agent RPCs (`tree`, `eval`, `playtest`) in Edit mode (docs/protocol.md). Connects by itself and reconnects
-- forever, applies every change without asking, works on local places only (PlaceId 0), and shows its telemetry
-- in a compact DockWidget (toolbar: Umbilical).

local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")

local Apply = require(script.Apply)
local Bridge = require(script.Bridge)
local Logs = require(script.Logs)
local UI = require(script.UI)
local Utf8 = require(script.Utf8)

local PROTOCOL = 1
local VERSION = "0.3.0"
local DEFAULT_PORT = 34873
local INITIAL_RETRY_SECONDS = 1
local MAX_RETRY_SECONDS = 10
local REFUSED_RETRY_SECONDS = 10
local MAX_ACTIVITY = 30

local pluginObject: Plugin = plugin

-- Only the edit DataModel syncs: play-test servers and clients load plugins too.
if RunService:IsRunning() then
	return
end

local state: UI.State = "connecting"
local detail = ""
local project = ""
local mount: Apply.Mount = "game"
local revision = 0
local lastSyncTime: string? = nil
local lastSyncLatencyMs: number? = nil
local lastErrors: { string } = {}
local serverError: string? = nil
local active = true
local syncDisabled = game.PlaceId ~= 0 or workspace:GetAttribute("UmbilicalDisableSync") == true
local sessionReady = false
local socket: any = nil
local pendingClient: any = nil
local connectGen = 0
local retryDelay = INITIAL_RETRY_SECONDS
local lastConnectError: string? = nil
local busyCount = 0
local busyDetail = ""
local sessionPort: number? = nil
local activity: { { time: string, level: string, text: string } } = {}
local topConnections: { RBXScriptConnection } = {}

type QueuedApply = {
	gen: number,
	message: { [string]: any },
}
local applyQueue: { QueuedApply } = {}
local applyRunning = false

-- A place can pin its server with a Workspace attribute (set by the project in $attributes), so a test place and
-- your own place never sync from the same server. Otherwise the port from the widget (per-place), or the default.
local function pinnedPort(): number?
	local pinned = workspace:GetAttribute("UmbilicalPort")
	return if type(pinned) == "number" then pinned else nil
end

local function placeStorageKey(): string?
	local name = game.Name
	if name == "" or name == "Place1" or name == "DataModel" then
		return nil
	end
	return name
end

local function loadPlacePort(): number?
	local key = placeStorageKey()
	if not key then
		return nil
	end
	local ok, saved = pcall(function()
		return pluginObject:GetSetting("PlacePorts")
	end)
	if ok and type(saved) == "table" and type(saved[key]) == "number" then
		return saved[key]
	end
	return nil
end

local function savePlacePort(port: number)
	sessionPort = port
	local key = placeStorageKey()
	if not key then
		return
	end
	pcall(function()
		local existing = pluginObject:GetSetting("PlacePorts")
		local map: { [string]: number } = if type(existing) == "table" then table.clone(existing) else {}
		map[key] = port
		pluginObject:SetSetting("PlacePorts", map)
	end)
end

local function currentPort(): number
	local pinned = pinnedPort()
	if pinned then
		return pinned
	end
	if sessionPort then
		return sessionPort
	end
	return loadPlacePort() or DEFAULT_PORT
end

local function log(message: string)
	print("[Umbilical] " .. message)
end

local ui: UI.Handle

local function render()
	local displayState: UI.State = if busyCount > 0 and state == "connected" then "busy" else state
	local displayDetail = if busyCount > 0 and state == "connected" then busyDetail else detail
	ui.render({
		version = VERSION,
		state = displayState,
		detail = displayDetail,
		project = project,
		revision = revision,
		instances = Apply.count(),
		logsCount = Logs.count(),
		lastSyncTime = lastSyncTime,
		lastSyncLatencyMs = lastSyncLatencyMs,
		port = currentPort(),
		portPinned = pinnedPort() ~= nil,
		placeId = game.PlaceId,
		serverError = serverError,
		lastErrors = lastErrors,
		activity = activity,
	})
end

local function record(level: string, text: string)
	table.insert(activity, {
		time = os.date("%H:%M:%S") :: string,
		level = level,
		text = text,
	})
	if #activity > MAX_ACTIVITY then
		table.remove(activity, 1)
	end
	render()
end

local function setState(newState: UI.State, newDetail: string?)
	state = newState
	detail = newDetail or ""
	render()
end

local function forceReconnect()
	connectGen += 1
	sessionReady = false
	retryDelay = INITIAL_RETRY_SECONDS
	lastConnectError = nil
	table.clear(applyQueue)
	if socket then
		local s = socket
		socket = nil
		pcall(s.Close, s)
	end
	if pendingClient then
		local c = pendingClient
		pendingClient = nil
		pcall(c.Close, c)
	end
end

ui = UI.create(pluginObject, {
	onPortChanged = function(newPort: number)
		savePlacePort(newPort)
		project = ""
		revision = 0
		serverError = nil
		lastErrors = {}
		record("info", `Port set to {newPort}`)
		if not syncDisabled then
			setState("connecting", `ws://127.0.0.1:{newPort}`)
			forceReconnect()
		end
	end,
	onUnpinPort = function()
		workspace:SetAttribute("UmbilicalPort", nil)
		record("info", "Unpinned Workspace.UmbilicalPort")
	end,
	onInvalidPort = function(raw: string)
		if raw == "pinned" then
			record("warn", "Port is pinned by Workspace.UmbilicalPort; unpin to edit")
		else
			record("warn", `Invalid port "{raw}" (expected 1024-65535)`)
		end
	end,
	onReconnect = function()
		record("info", "Reconnecting...")
		if not syncDisabled then
			setState("connecting", `ws://127.0.0.1:{currentPort()}`)
			forceReconnect()
		end
	end,
	onClearActivity = function()
		table.clear(activity)
		render()
	end,
})

if workspace:GetAttribute("UmbilicalOpenWidget") == true then
	ui.setOpen(true)
end

table.insert(
	topConnections,
	workspace:GetAttributeChangedSignal("UmbilicalOpenWidget"):Connect(function()
		local open = workspace:GetAttribute("UmbilicalOpenWidget")
		if type(open) == "boolean" then
			ui.setOpen(open)
		end
	end)
)

-- Connection ------------------------------------------------------------------------------------------------------

local function send(message: { [string]: any }): (boolean, string?)
	if not socket then
		return false, "not connected"
	end
	local okEnc, encoded = pcall(HttpService.JSONEncode, HttpService, message)
	if not okEnc then
		local errText = tostring(encoded)
		log("encode failed: " .. errText)
		return false, "encode failed: " .. errText
	end
	local okSend, sendErr = pcall(function()
		socket:Send(encoded)
	end)
	if not okSend then
		local errText = tostring(sendErr)
		log("send failed: " .. errText)
		return false, errText
	end
	return true, nil
end

local function applied(newRevision: number, errors: { string }, kind: string, latencyMs: number)
	revision = newRevision
	lastSyncTime = os.date("%H:%M:%S") :: string
	lastSyncLatencyMs = latencyMs
	lastErrors = errors
	for _, err in errors do
		log(err)
	end
	send({ type = "ack", revision = newRevision, errors = errors })
	local roundedMs = math.max(0, math.floor(latencyMs + 0.5))
	if #errors > 0 then
		record("error", `{kind} r{newRevision}: {#errors} error(s) ({roundedMs} ms)`)
	else
		record("ok", `{kind} r{newRevision} ({Apply.count()} inst, {roundedMs} ms)`)
	end
end

local function drainApplyQueue()
	if applyRunning then
		return
	end
	applyRunning = true
	task.spawn(function()
		while #applyQueue > 0 do
			local item = table.remove(applyQueue, 1) :: QueuedApply
			if not active or syncDisabled or item.gen ~= connectGen then
				continue
			end
			local msg = item.message
			if msg.type == "sync" then
				serverError = nil
				local syncMount: Apply.Mount = if type(msg.root) == "table"
						and msg.root.className ~= "DataModel"
					then "ServerStorage"
					elseif type(msg.root) == "table" and msg.root.className == "DataModel" then "game"
					else mount
				local t0 = os.clock()
				local okApply, result = pcall(Apply.sync, msg.root, syncMount)
				local latencyMs = (os.clock() - t0) * 1000
				if not active or syncDisabled or item.gen ~= connectGen then
					continue
				end
				local errors: { string } = if okApply and type(result) == "table"
					then result
					else { `sync failed: {tostring(result)}` }
				state = "connected"
				detail = `ws://127.0.0.1:{currentPort()}`
				applied(tonumber(msg.revision) or revision, errors, "Synced", latencyMs)
			elseif msg.type == "patch" then
				serverError = nil
				local t0 = os.clock()
				local okApply, result = pcall(Apply.patch, msg)
				local latencyMs = (os.clock() - t0) * 1000
				if not active or syncDisabled or item.gen ~= connectGen then
					continue
				end
				local errors: { string } = if okApply and type(result) == "table"
					then result
					else { `patch failed: {tostring(result)}` }
				applied(tonumber(msg.revision) or revision, errors, "Patched", latencyMs)
			end
		end
		applyRunning = false
	end)
end

local function handleRequest(message: { [string]: any })
	local id = message.id
	local action = message.action
	if type(id) ~= "string" or type(action) ~= "string" then
		return
	end
	local params = if type(message.params) == "table" then message.params else {}
	-- Run each RPC in its own thread so slow actions (playtest/eval) never block sync patches or log flushing.
	task.spawn(function()
		local countedBusy = action == "eval" or action == "playtest"
		if countedBusy then
			busyCount += 1
			busyDetail = `Running {action}...`
			record("info", `RPC {action}`)
		end
		local ok, result, err = Bridge.handle(action, params)
		if countedBusy then
			busyCount = math.max(0, busyCount - 1)
			if busyCount == 0 then
				busyDetail = ""
			end
		end
		if ok then
			local sent, sendErr = send({ type = "response", id = id, ok = true, result = result })
			if not sent and sendErr and string.sub(sendErr, 1, 14) == "encode failed:" then
				local safeErr = Utf8.sanitize(sendErr)
				send({ type = "response", id = id, ok = false, error = safeErr })
				record("error", `RPC {action}: {safeErr}`)
			elseif countedBusy then
				record("ok", `RPC {action} finished`)
			else
				render()
			end
		else
			local safeErr = Utf8.sanitize(tostring(err or "request failed"))
			send({ type = "response", id = id, ok = false, error = safeErr })
			record("error", `RPC {action}: {safeErr}`)
		end
	end)
end

local function onMessage(raw: string, msgGen: number)
	local ok, message = pcall(HttpService.JSONDecode, HttpService, raw)
	if not ok or type(message) ~= "table" then
		log("invalid JSON message from server: " .. tostring(message))
		record("warn", "Invalid server message")
		return
	end
	if message.type == "welcome" then
		sessionReady = true
		retryDelay = INITIAL_RETRY_SECONDS
		lastConnectError = nil
		project = message.project or "?"
		mount = if message.mount == "ServerStorage" then "ServerStorage" else "game"
		serverError = nil
		log(`connected to {message.server or "umbilical"} serving {project}`)
		record("ok", `Connected to {project}`)
	elseif message.type == "refused" then
		sessionReady = false
		setState("refused", message.reason)
		log("refused: " .. tostring(message.reason))
		record("error", "Refused: " .. tostring(message.reason))
	elseif message.type == "sync" or message.type == "patch" then
		table.insert(applyQueue, { gen = msgGen, message = message })
		drainApplyQueue()
	elseif message.type == "error" then
		serverError = message.message
		log("project error: " .. tostring(message.message))
		record("error", "Project error")
	elseif message.type == "request" then
		handleRequest(message)
	end
end

local function startLogs()
	Logs.start(function(entries)
		if not sessionReady or not socket or syncDisabled or state == "refused" then
			return false
		end
		local okEnc, encoded =
			pcall(HttpService.JSONEncode, HttpService, { type = "logs", entries = entries })
		if not okEnc then
			local valid: { Logs.Entry } = {}
			for _, entry in entries do
				local okOne = pcall(HttpService.JSONEncode, HttpService, entry)
				if okOne then
					table.insert(valid, entry)
				else
					log("dropped unencodable log entry")
				end
			end
			if #valid == 0 then
				return true
			end
			okEnc, encoded = pcall(HttpService.JSONEncode, HttpService, { type = "logs", entries = valid })
			if not okEnc then
				return true
			end
		end
		local okSend, sendErr = pcall(function()
			socket:Send(encoded)
		end)
		if okSend then
			render()
			return true
		end
		log("log send failed: " .. tostring(sendErr))
		return false
	end)
end

-- One connection: returns when it closes.
local function connectOnce()
	local myGen = connectGen
	local targetPort = currentPort()
	local ok, client = pcall(function()
		return HttpService:CreateWebStreamClient(Enum.WebStreamClientType.WebSocket, {
			Url = `ws://127.0.0.1:{targetPort}`,
		})
	end)
	if not ok then
		local errText = tostring(client)
		if myGen == connectGen and not syncDisabled then
			if errText ~= lastConnectError then
				lastConnectError = errText
				record("warn", `Connect failed: {errText}`)
			end
			setState("connecting", errText)
		end
		return
	end
	pendingClient = client
	local closed = false
	local opened = false
	local started = os.clock()
	local connections = {
		client.Opened:Connect(function()
			if myGen ~= connectGen or not active or syncDisabled then
				return
			end
			opened = true
			if pendingClient == client then
				pendingClient = nil
			end
			socket = client
			send({
				type = "hello",
				protocol = PROTOCOL,
				client = "umbilical-plugin " .. VERSION,
				placeId = game.PlaceId,
				placeName = game.Name,
				capabilities = { "logs", "rpc" },
			})
		end),
		client.MessageReceived:Connect(function(raw: string)
			if myGen ~= connectGen or not active or syncDisabled then
				return
			end
			onMessage(raw, myGen)
		end),
		client.Error:Connect(function(_status, message)
			if myGen ~= connectGen or not active or syncDisabled then
				closed = true
				return
			end
			local errText = tostring(message)
			if state ~= "refused" and state ~= "disabled" then
				if opened and errText ~= lastConnectError then
					lastConnectError = errText
					record("warn", `Socket error: {errText}`)
				end
				setState("connecting", errText)
			end
			closed = true
		end),
		client.Closed:Connect(function()
			closed = true
		end),
	}
	while not closed and active and not syncDisabled and myGen == connectGen do
		if not opened and os.clock() - started > 5 then
			break -- no answer: try again
		end
		task.wait(0.05)
	end
	for _, connection in connections do
		connection:Disconnect()
	end
	if pendingClient == client then
		pendingClient = nil
	end
	if socket == client then
		socket = nil
	end
	sessionReady = false
	pcall(client.Close, client)
	if myGen == connectGen and not syncDisabled and (state == "connected" or state == "busy") then
		log("disconnected; reconnecting")
		record("warn", "Disconnected; reconnecting")
		setState("connecting", `ws://127.0.0.1:{currentPort()}`)
	end
end

table.insert(
	topConnections,
	workspace:GetAttributeChangedSignal("UmbilicalPort"):Connect(function()
		local portNow = currentPort()
		record("info", `Port changed to {portNow}`)
		if not syncDisabled then
			setState("connecting", `ws://127.0.0.1:{portNow}`)
			forceReconnect()
		else
			render()
		end
	end)
)

table.insert(
	topConnections,
	pluginObject.Unloading:Connect(function()
		active = false
		Logs.stop()
		ui.destroy()
		forceReconnect()
		Apply.cleanup()
		for _, conn in topConnections do
			conn:Disconnect()
		end
		table.clear(topConnections)
	end)
)

if game.PlaceId ~= 0 then
	-- Syncing files into a published place could overwrite work there: local place files only.
	setState("disabled", `Published place (PlaceId {game.PlaceId}); Umbilical syncs local places only`)
	return
end

local function updateDisabledState()
	local nowDisabled = workspace:GetAttribute("UmbilicalDisableSync") == true
	if nowDisabled == syncDisabled then
		return
	end
	syncDisabled = nowDisabled
	if syncDisabled then
		Logs.stop()
		forceReconnect()
		setState("disabled", "Disabled by Workspace.UmbilicalDisableSync")
		record("info", "Sync disabled by Workspace.UmbilicalDisableSync")
	else
		startLogs()
		setState("connecting", `ws://127.0.0.1:{currentPort()}`)
		forceReconnect()
		record("info", "Sync re-enabled")
	end
end

table.insert(
	topConnections,
	workspace:GetAttributeChangedSignal("UmbilicalDisableSync"):Connect(updateDisabledState)
)

if syncDisabled then
	setState("disabled", "Disabled by Workspace.UmbilicalDisableSync")
else
	startLogs()
	setState("connecting", `ws://127.0.0.1:{currentPort()}`)
end

task.spawn(function()
	while active do
		if syncDisabled then
			task.wait(0.1)
			continue
		end
		local genBefore = connectGen
		connectOnce()
		if not active then
			break
		end
		if connectGen == genBefore and not syncDisabled then
			local delaySeconds = if state == "refused" then REFUSED_RETRY_SECONDS else retryDelay
			if state ~= "refused" then
				retryDelay = math.min(MAX_RETRY_SECONDS, retryDelay * 2)
			end
			local slept = 0
			while active and not syncDisabled and connectGen == genBefore and slept < delaySeconds do
				task.wait(0.05)
				slept += 0.05
			end
		end
	end
end)
