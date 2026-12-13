--!strict
-- Umbilical Studio plugin: keeps the open place in sync with `umbilical serve`, streams Output logs, and handles
-- agent RPCs (`tree`, `eval`, `playtest`) in Edit mode (docs/reference/protocol.md). Connects by itself and reconnects
-- forever, applies every change without asking, syncs a local place by itself and a published
-- (cloud) place after Sync once, or by itself once remembered on this device (docs/engineering/pairing.md), and shows its
-- telemetry in a compact DockWidget (toolbar: Umbilical).

local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local Selection = game:GetService("Selection")

local Apply = require(script.Apply)
local Bridge = require(script.Bridge)
local Logs = require(script.Logs)
local Trust = require(script.Trust)
local UI = require(script.UI)
local Utf8 = require(script.Utf8)

local PROTOCOL = 1
local VERSION = "0.7.0"
local DEFAULT_PORT = 34873
local INITIAL_RETRY_SECONDS = 1
local MAX_RETRY_SECONDS = 10
local REFUSED_RETRY_SECONDS = 10
local MAX_ACTIVITY = 30
local MAX_HISTORY = 20
local MAX_HISTORY_PATHS = 40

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
local rebuildNeeded: { string } = {}
local serverError: string? = nil
local active = true
local paused = false
local pendingRevisions = 0
-- A published (cloud) place could hold work that a sync would overwrite. The plugin connects asking the server to
-- wait (`confirm`), and sends `start` only after Sync once, or by itself when this device remembers the place for
-- the same project checkout and the place has not changed since (docs/engineering/pairing.md). The project's
-- servePlaceIds/blockedPlaceIds still apply on the server.
-- Hidden Studio opens a local file. This test stand-in only makes a local place more cautious and keeps its
-- bindings separate from real published places because hidden Studio shares the user's plugin settings.
local testPlaceId = workspace:GetAttribute("UmbilicalTestPlaceId")
local isTestPlace = game.PlaceId == 0 and type(testPlaceId) == "number" and testPlaceId > 0
local placeId = if isTestPlace then testPlaceId :: number else game.PlaceId
local publishedPlace = placeId ~= 0
local BINDING_KEY = Trust.key(if isTestPlace then 0 else game.GameId, placeId)
local BINDING_SETTING = if isTestPlace then "TrustedPlacesTest" else Trust.SETTING
-- Consent for this session, bound to the server that got it: the projectId confirmed (current servers), or
-- `legacyConfirmed` for a server that sends no projectId (older than this plugin, so it cannot wait for `start`).
local confirmedProjectId: string? = nil
local legacyConfirmed = false
-- Disable sync in a published place: off until Enable sync, for this session only (an attribute would be saved
-- into the place).
local sessionOff = false
local syncedThisSession = false
-- The fingerprint of the place as it opened, taken before this session's first sync.
local sessionOpenDigest: string? = nil
local welcomeInfo: { projectId: string?, roots: { string } }? = nil
local awaiting: { project: string, reason: string?, canRemember: boolean }? = nil
local remembered = false
local digestGen = 0
local digestPending = false

local function disabledReason(): string?
	if workspace:GetAttribute("UmbilicalDisableSync") == true then
		return "Disabled by Workspace.UmbilicalDisableSync"
	elseif publishedPlace and sessionOff then
		return "Sync turned off for this session"
	end
	return nil
end

local function loadBinding(): Trust.Binding?
	local ok, stored = pcall(function()
		return pluginObject:GetSetting(BINDING_SETTING)
	end)
	return if ok then Trust.binding(stored, BINDING_KEY) else nil
end

local function saveBinding(binding: Trust.Binding?)
	pcall(function()
		local stored = pluginObject:GetSetting(BINDING_SETTING)
		pluginObject:SetSetting(BINDING_SETTING, Trust.with(stored, BINDING_KEY, binding))
	end)
	remembered = binding ~= nil
end

remembered = publishedPlace and loadBinding() ~= nil

local function digestOfRoots(names: { string }): string?
	local roots: { Instance } = {}
	for _, name in names do
		local okService, service = pcall(function()
			return game:FindService(name)
		end)
		local inst: Instance? = if okService and service then service else game:FindFirstChild(name)
		if inst then
			table.insert(roots, inst)
		end
	end
	local ok, digest = pcall(Trust.digest, roots)
	return if ok then digest else nil
end

-- Stores the fingerprint the last acknowledged sync left, so the next session can tell nobody changed the place.
local function refreshLastDigest()
	digestPending = false
	local info = welcomeInfo
	local binding = loadBinding()
	if not info or not binding or binding.projectId ~= info.projectId then
		return
	end
	binding.lastDigest = digestOfRoots(binding.roots)
	saveBinding(binding)
end

-- At most one fingerprint every 5 s while syncing.
local function scheduleLastDigest()
	if not publishedPlace or not remembered then
		return
	end
	digestGen += 1
	local myGen = digestGen
	digestPending = true
	task.delay(5, function()
		if myGen == digestGen and digestPending then
			refreshLastDigest()
		end
	end)
end

local syncDisabled = disabledReason() ~= nil
local updateDisabledState: () -> ()
local sessionReady = false
local socket: any = nil
local pendingClient: any = nil
local connectGen = 0
local retryDelay = INITIAL_RETRY_SECONDS
local lastConnectError: string? = nil
local busyCount = 0
local busyDetail = ""
local sessionPort: number? = nil
local history: { UI.HistoryEntry } = {}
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

local function resolveInstancePath(pathText: string): Instance?
	local segments: { string } = {}
	for part in string.gmatch(pathText, "[^.]+") do
		table.insert(segments, part)
	end
	if #segments > 0 and (segments[1] == "game" or segments[1] == "DataModel") then
		table.remove(segments, 1)
	end
	local function walk(count: number): Instance?
		if count <= 0 then
			return nil
		end
		local current: Instance = game
		for i = 1, count do
			local seg = segments[i]
			local nextInst: Instance? = current:FindFirstChild(seg)
			if not nextInst and i == 1 then
				local okSvc, svc = pcall(function()
					return game:FindService(seg)
				end)
				if okSvc and svc then
					nextInst = svc
				end
			end
			if not nextInst then
				return nil
			end
			current = nextInst
		end
		return current
	end
	local exact = walk(#segments)
	if exact and exact ~= game then
		return exact
	end
	if #segments > 1 then
		-- Rebuild-needed paths end in `.PropertyName`; try the parent instance path.
		return walk(#segments - 1)
	end
	return nil
end

local function buildErrorItems(): { UI.ErrorItem }
	local items: { UI.ErrorItem } = {}
	if serverError then
		table.insert(items, {
			kind = "server",
			path = nil,
			message = "Project error: " .. serverError,
		})
	end
	for _, err in lastErrors do
		local path = string.match(err, "^(.-):%s")
		table.insert(items, {
			kind = "apply",
			path = if path and path ~= "" then path else nil,
			message = err,
		})
	end
	for _, propPath in rebuildNeeded do
		table.insert(items, {
			kind = "rebuild",
			path = propPath,
			message = `{propPath} (NotScriptable — rebuild place to apply)`,
		})
	end
	return items
end

local ui: UI.Handle

local function render()
	local displayState: UI.State
	local displayDetail: string
	if syncDisabled then
		displayState = "disabled"
		displayDetail = detail
	elseif paused then
		displayState = "paused"
		displayDetail = if pendingRevisions > 0 then `{pendingRevisions} pending` else "Paused"
	elseif busyCount > 0 and state == "connected" then
		displayState = "busy"
		displayDetail = busyDetail
	else
		displayState = state
		displayDetail = detail
	end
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
		placeId = placeId,
		paused = paused,
		pendingRevisions = pendingRevisions,
		serverError = serverError,
		lastErrors = lastErrors,
		errorItems = buildErrorItems(),
		history = history,
		activity = activity,
		awaiting = if syncDisabled then nil else awaiting,
		remembered = remembered,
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
	awaiting = nil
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

-- Defined with the connection below: sends `start` (or, for an older server, reconnects for a fresh sync).
local startSync: (reason: string) -> ()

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
		record("info", "Reconnecting…")
		if not syncDisabled then
			setState("connecting", `ws://127.0.0.1:{currentPort()}`)
			forceReconnect()
		end
	end,
	onTogglePause = function()
		if syncDisabled then
			return
		end
		if not paused then
			paused = true
			pendingRevisions = 0
			if digestPending then
				refreshLastDigest()
			end
			record("info", "Sync paused for this session")
		else
			local hadPending = pendingRevisions > 0
			paused = false
			pendingRevisions = 0
			record("info", if hadPending then "Resuming with a full sync…" else "Sync resumed")
			if hadPending or not sessionReady then
				setState("connecting", `ws://127.0.0.1:{currentPort()}`)
				forceReconnect()
			else
				setState("connecting", `ws://127.0.0.1:{currentPort()}`)
				forceReconnect()
			end
		end
	end,
	onSetSyncDisabled = function(disabled: boolean)
		if publishedPlace then
			-- Session-only: an attribute would be saved into the published place. Turning sync off also drops
			-- this session's consent, so turning it back on asks again unless the place is remembered.
			sessionOff = disabled
			if disabled then
				confirmedProjectId = nil
				legacyConfirmed = false
			end
			if not disabled and workspace:GetAttribute("UmbilicalDisableSync") ~= nil then
				workspace:SetAttribute("UmbilicalDisableSync", nil)
			end
			updateDisabledState()
		else
			workspace:SetAttribute("UmbilicalDisableSync", if disabled then true else nil)
		end
	end,
	onSyncOnce = function()
		startSync("Sync once")
	end,
	onSyncAlways = function()
		local info = welcomeInfo
		if not info or not info.projectId then
			startSync("Sync once")
			return
		end
		saveBinding({
			projectId = info.projectId,
			project = project,
			savedAt = os.time(),
			roots = info.roots,
			openDigest = sessionOpenDigest,
			lastDigest = nil,
		})
		record("ok", `This device now syncs {project} into this place without asking`)
		startSync("Always for this place")
	end,
	onForgetPlace = function()
		saveBinding(nil)
		record("info", "Forgot this place: the next session asks before syncing")
	end,
	onSelectInstance = function(path: string)
		local target = resolveInstancePath(path)
		if target then
			Selection:Set({ target })
			record("info", `Selected {target:GetFullName()}`)
		else
			record("warn", `Cannot select {path} (not found in DataModel)`)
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

startSync = function(reason: string)
	local info = welcomeInfo
	awaiting = nil
	if info and info.projectId then
		confirmedProjectId = info.projectId
		if socket and send({ type = "start" }) then
			sessionReady = true
			record("info", `{reason}: syncing {project}`)
		else
			-- The socket closed meanwhile: the next connection starts by itself (this project is confirmed).
			setState("connecting", `ws://127.0.0.1:{currentPort()}`)
			forceReconnect()
		end
	else
		-- A server older than the plugin sent its sync before consent, and the plugin dropped it: reconnect for a
		-- fresh one.
		legacyConfirmed = true
		record("info", `{reason}: reconnecting for a full sync`)
		setState("connecting", `ws://127.0.0.1:{currentPort()}`)
		forceReconnect()
	end
	render()
end

local function appendPath(out: { string }, seen: { [string]: boolean }, path: string)
	if #out >= MAX_HISTORY_PATHS or seen[path] then
		return
	end
	seen[path] = true
	table.insert(out, path)
end

local function collectNodePaths(node: any, parentPath: string, out: { string }, seen: { [string]: boolean })
	if #out >= MAX_HISTORY_PATHS or type(node) ~= "table" or type(node.name) ~= "string" then
		return
	end
	local path = if parentPath == "" then node.name else `{parentPath}.{node.name}`
	appendPath(out, seen, path)
	if type(node.children) == "table" then
		for _, child in node.children do
			collectNodePaths(child, path, out, seen)
			if #out >= MAX_HISTORY_PATHS then
				break
			end
		end
	end
end

local function collectPatchPaths(msg: any): { string }
	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	if type(msg.removed) == "table" then
		for _, id in msg.removed do
			appendPath(out, seen, Apply.pathForId(tostring(id)) or `#{tostring(id)}`)
		end
	end
	if type(msg.added) == "table" then
		for _, addition in msg.added do
			if type(addition) == "table" then
				local parentPath = Apply.pathForId(tostring(addition.parentId))
					or `#{tostring(addition.parentId)}`
				collectNodePaths(addition.node, parentPath, out, seen)
			end
		end
	end
	if type(msg.updated) == "table" then
		for _, update in msg.updated do
			if type(update) == "table" then
				appendPath(out, seen, Apply.pathForId(tostring(update.id)) or `#{tostring(update.id)}`)
			end
		end
	end
	return out
end

local function collectSyncPaths(root: any, syncMount: Apply.Mount): { string }
	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	if type(root) ~= "table" then
		return out
	end
	if syncMount == "ServerStorage" then
		collectNodePaths(root, "ServerStorage", out, seen)
	elseif type(root.children) == "table" then
		for _, child in root.children do
			if type(child) == "table" and type(child.name) == "string" then
				appendPath(out, seen, `game.{child.name}`)
			end
		end
	end
	return out
end

local function recordHistory(
	newRevision: number,
	kind: string,
	addedCount: number,
	updatedCount: number,
	removedCount: number,
	latencyMs: number,
	errCount: number,
	paths: { string }
)
	table.insert(history, {
		revision = newRevision,
		kind = kind,
		time = lastSyncTime or (os.date("%H:%M:%S") :: string),
		added = addedCount,
		updated = updatedCount,
		removed = removedCount,
		latencyMs = latencyMs,
		errors = errCount,
		paths = paths,
	})
	if #history > MAX_HISTORY then
		table.remove(history, 1)
	end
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
	scheduleLastDigest()
	local took = if latencyMs < 0.5 then "<1 ms" else `{math.floor(latencyMs + 0.5)} ms`
	if #errors > 0 then
		record(
			"error",
			`r{newRevision}: {#errors} change{if #errors == 1 then "" else "s"} failed to apply ({took})`
		)
	elseif kind == "Synced" then
		record("ok", `Full sync r{newRevision}: {Apply.count()} instances in {took}`)
	else
		record("ok", `Synced r{newRevision} in {took}`)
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
			if not active or syncDisabled or paused or item.gen ~= connectGen then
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
				local paths = collectSyncPaths(msg.root, syncMount)
				local t0 = os.clock()
				local okApply, result = pcall(Apply.sync, msg.root, syncMount)
				local latencyMs = (os.clock() - t0) * 1000
				if not active or syncDisabled or paused or item.gen ~= connectGen then
					continue
				end
				local errors: { string } = if okApply and type(result) == "table"
					then result
					else { `sync failed: {tostring(result)}` }
				local rev = tonumber(msg.revision) or revision
				syncedThisSession = true
				lastSyncTime = os.date("%H:%M:%S") :: string
				recordHistory(rev, "Sync", Apply.count(), 0, 0, latencyMs, #errors, paths)
				state = "connected"
				detail = `ws://127.0.0.1:{currentPort()}`
				applied(rev, errors, "Synced", latencyMs)
			elseif msg.type == "patch" then
				serverError = nil
				local paths = collectPatchPaths(msg)
				local addedCount = if type(msg.added) == "table" then #msg.added else 0
				local updatedCount = if type(msg.updated) == "table" then #msg.updated else 0
				local removedCount = if type(msg.removed) == "table" then #msg.removed else 0
				local t0 = os.clock()
				local okApply, result = pcall(Apply.patch, msg)
				local latencyMs = (os.clock() - t0) * 1000
				if not active or syncDisabled or paused or item.gen ~= connectGen then
					continue
				end
				local errors: { string } = if okApply and type(result) == "table"
					then result
					else { `patch failed: {tostring(result)}` }
				local rev = tonumber(msg.revision) or revision
				lastSyncTime = os.date("%H:%M:%S") :: string
				recordHistory(rev, "Patch", addedCount, updatedCount, removedCount, latencyMs, #errors, paths)
				applied(rev, errors, "Patched", latencyMs)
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
		retryDelay = INITIAL_RETRY_SECONDS
		lastConnectError = nil
		project = message.project or "?"
		mount = if message.mount == "ServerStorage" then "ServerStorage" else "game"
		serverError = nil
		rebuildNeeded = if type(message.rebuildNeeded) == "table"
			then table.clone(message.rebuildNeeded)
			else {}
		log(`connected to {message.server or "umbilical"} serving {project}`)
		local projectId: string? = if type(message.projectId) == "string" then message.projectId else nil
		local roots: { string } = {}
		if type(message.roots) == "table" then
			for _, name in message.roots do
				if type(name) == "string" then
					table.insert(roots, name)
				end
			end
		end
		welcomeInfo = { projectId = projectId, roots = roots }

		local function begin(text: string)
			-- A server without projectId sends the sync by itself; a current one waits for `start`.
			if projectId then
				send({ type = "start" })
			end
			sessionReady = true
			awaiting = nil
			record("ok", text)
		end

		if not publishedPlace then
			begin(`Connected to {project}`)
			return
		end
		if not projectId then
			if legacyConfirmed then
				begin(`Connected to {project}`)
			else
				awaiting = {
					project = project,
					reason = "This server is older than the plugin, so this place cannot be remembered.",
					canRemember = false,
				}
				record("info", `Connected to {project}; waiting for Sync once`)
			end
			return
		end
		if not syncedThisSession then
			sessionOpenDigest = digestOfRoots(roots)
		end
		if confirmedProjectId == projectId then
			begin(`Connected to {project}`)
			return
		end
		local binding = loadBinding()
		local digestNow: string? = nil
		if binding then
			digestNow = if not syncedThisSession
					and table.concat(binding.roots, ",") == table.concat(roots, ",")
				then sessionOpenDigest
				else digestOfRoots(binding.roots)
		end
		local trusted, why = Trust.decide(binding, projectId, digestNow)
		if trusted and binding then
			binding.roots = roots
			if not syncedThisSession then
				binding.openDigest = sessionOpenDigest
			end
			saveBinding(binding)
			confirmedProjectId = projectId
			begin(`Remembered place: syncing {project}`)
		else
			awaiting = { project = project, reason = why, canRemember = true }
			record("info", why or `Connected to {project}; waiting for Sync once or Always`)
		end
	elseif message.type == "refused" then
		sessionReady = false
		setState("refused", message.reason)
		log("refused: " .. tostring(message.reason))
		record("error", "Refused: " .. tostring(message.reason))
	elseif message.type == "rebuildNeeded" then
		if type(message.properties) == "table" then
			rebuildNeeded = table.clone(message.properties)
			render()
		end
	elseif message.type == "sync" or message.type == "patch" then
		if not sessionReady then
			-- Only a server older than the plugin sends a sync before `start`: never applied without consent.
			return
		end
		if paused then
			pendingRevisions += 1
			record("info", `Paused: deferred {message.type} r{tostring(message.revision or "?")}`)
			return
		end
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
				capabilities = { "logs", "rpc", "confirm" },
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
	awaiting = nil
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
		if digestPending then
			pcall(refreshLastDigest)
		end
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

function updateDisabledState()
	local reason = disabledReason()
	local nowDisabled = reason ~= nil
	if nowDisabled == syncDisabled then
		return
	end
	syncDisabled = nowDisabled
	if reason then
		Logs.stop()
		forceReconnect()
		setState("disabled", reason)
		record("info", `Sync disabled: {reason}`)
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

local initialReason = disabledReason()
if initialReason then
	setState("disabled", initialReason)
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
