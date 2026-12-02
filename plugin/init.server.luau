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

local PROTOCOL = 1
local VERSION = "0.3.0"
local DEFAULT_PORT = 34873
local RETRY_SECONDS = 2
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
local lastErrors: { string } = {}
local serverError: string? = nil
local active = true
local socket: any = nil
local pendingClient: any = nil
local connectGen = 0
local sessionPort: number? = nil
local activity: { { time: string, level: string, text: string } } = {}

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
	ui.render({
		version = VERSION,
		state = state,
		detail = detail,
		project = project,
		revision = revision,
		instances = Apply.count(),
		logsCount = Logs.count(),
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
		if state ~= "disabled" then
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
		if state ~= "disabled" then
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

workspace:GetAttributeChangedSignal("UmbilicalOpenWidget"):Connect(function()
	local open = workspace:GetAttribute("UmbilicalOpenWidget")
	if type(open) == "boolean" then
		ui.setOpen(open)
	end
end)

-- Connection ------------------------------------------------------------------------------------------------------

local function send(message: { [string]: any }): boolean
	if not socket then
		return false
	end
	local ok = pcall(function()
		socket:Send(HttpService:JSONEncode(message))
	end)
	return ok
end

local function applied(newRevision: number, errors: { string }, kind: string)
	revision = newRevision
	lastErrors = errors
	for _, err in errors do
		log(err)
	end
	send({ type = "ack", revision = newRevision, errors = errors })
	if #errors > 0 then
		record("error", `{kind} r{newRevision}: {#errors} error(s)`)
	else
		record("ok", `{kind} r{newRevision} ({Apply.count()} inst)`)
	end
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
		local prevState: UI.State = state
		local prevDetail = detail
		if action == "eval" or action == "playtest" then
			setState("busy", `Running {action}...`)
			record("info", `RPC {action}`)
		end
		local ok, result, err = Bridge.handle(action, params)
		if state == "busy" then
			setState(prevState, prevDetail)
		end
		if ok then
			send({ type = "response", id = id, ok = true, result = result })
			if action == "eval" or action == "playtest" then
				record("ok", `RPC {action} finished`)
			end
		else
			send({ type = "response", id = id, ok = false, error = err or "request failed" })
			record("error", `RPC {action}: {tostring(err)}`)
		end
	end)
end

local function onMessage(raw: string)
	local ok, message = pcall(HttpService.JSONDecode, HttpService, raw)
	if not ok or type(message) ~= "table" then
		return
	end
	if message.type == "welcome" then
		project = message.project or "?"
		mount = if message.mount == "ServerStorage" then "ServerStorage" else "game"
		serverError = nil
		log(`connected to {message.server or "umbilical"} serving {project}`)
		record("ok", `Connected to {project}`)
	elseif message.type == "refused" then
		setState("refused", message.reason)
		log("refused: " .. tostring(message.reason))
		record("error", "Refused: " .. tostring(message.reason))
	elseif message.type == "sync" then
		local syncMount: Apply.Mount = if type(message.root) == "table"
				and message.root.className ~= "DataModel"
			then "ServerStorage"
			elseif type(message.root) == "table" and message.root.className == "DataModel" then "game"
			else mount
		applied(message.revision, Apply.sync(message.root, syncMount), "Synced")
		setState("connected", `ws://127.0.0.1:{currentPort()}`)
	elseif message.type == "patch" then
		serverError = nil
		applied(message.revision, Apply.patch(message), "Patched")
	elseif message.type == "error" then
		serverError = message.message
		log("project error: " .. tostring(message.message))
		record("error", "Project error")
	elseif message.type == "request" then
		handleRequest(message)
	end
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
		if myGen == connectGen and state ~= "disabled" then
			setState("connecting", tostring(client))
		end
		return
	end
	pendingClient = client
	local closed = false
	local opened = false
	local started = os.clock()
	local connections = {
		client.Opened:Connect(function()
			if myGen ~= connectGen or not active then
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
			if myGen ~= connectGen or not active then
				return
			end
			onMessage(raw)
		end),
		client.Error:Connect(function(_status, message)
			if myGen ~= connectGen or not active then
				closed = true
				return
			end
			if state ~= "refused" and state ~= "disabled" then
				setState("connecting", tostring(message))
			end
			closed = true
		end),
		client.Closed:Connect(function()
			closed = true
		end),
	}
	while not closed and active and myGen == connectGen do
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
	pcall(client.Close, client)
	if myGen == connectGen and (state == "connected" or state == "busy") then
		log("disconnected; reconnecting")
		record("warn", "Disconnected; reconnecting")
		setState("connecting", `ws://127.0.0.1:{currentPort()}`)
	end
end

workspace:GetAttributeChangedSignal("UmbilicalPort"):Connect(function()
	local portNow = currentPort()
	record("info", `Port changed to {portNow}`)
	if state ~= "disabled" then
		setState("connecting", `ws://127.0.0.1:{portNow}`)
		forceReconnect()
	else
		render()
	end
end)

pluginObject.Unloading:Connect(function()
	active = false
	Logs.stop()
	ui.destroy()
	forceReconnect()
end)

if game.PlaceId ~= 0 then
	-- Syncing files into a published place could overwrite work there: local place files only.
	setState("disabled", `Published place (PlaceId {game.PlaceId}); Umbilical syncs local places only`)
	return
end

if workspace:GetAttribute("UmbilicalDisableSync") == true then
	setState("disabled", "Disabled by Workspace.UmbilicalDisableSync")
	return
end

Logs.start(function(entries)
	if not socket or state == "refused" or state == "disabled" then
		return false
	end
	local ok = send({ type = "logs", entries = entries })
	if ok then
		render()
	end
	return ok
end)

setState("connecting", `ws://127.0.0.1:{currentPort()}`)
task.spawn(function()
	while active do
		local genBefore = connectGen
		connectOnce()
		if not active then
			break
		end
		if connectGen == genBefore then
			local delaySeconds = if state == "refused" then REFUSED_RETRY_SECONDS else RETRY_SECONDS
			local slept = 0
			while active and connectGen == genBefore and slept < delaySeconds do
				task.wait(0.05)
				slept += 0.05
			end
		end
	end
end)
