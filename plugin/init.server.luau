--!strict
-- Umbilical Studio plugin: keeps the open place in sync with `umbilical serve` (docs/protocol.md).
-- Connects by itself and reconnects forever, applies every change without asking, works on local places only
-- (PlaceId 0), and shows its state in a small widget (toolbar: Umbilical > Status).

local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")

local Apply = require(script.Apply)

local PROTOCOL = 1
local VERSION = "0.1.1"
local DEFAULT_PORT = 34873
local RETRY_SECONDS = 2
local REFUSED_RETRY_SECONDS = 10

local pluginObject: Plugin = plugin

-- Only the edit DataModel syncs: play-test servers and clients load plugins too.
if RunService:IsRunning() then
	return
end

type State = "disabled" | "connecting" | "connected" | "refused"

local state: State = "connecting"
local detail = ""
local project = ""
local revision = 0
local lastErrors: { string } = {}
local serverError: string? = nil
local active = true
local socket: any = nil

-- A place can pin its server with a Workspace attribute (set by the project in $attributes), so a test place and
-- your own place never sync from the same server. Otherwise the port from the widget, or the default.
local function port(): number
	local pinned = workspace:GetAttribute("UmbilicalPort")
	if type(pinned) == "number" then
		return pinned
	end
	local saved = pluginObject:GetSetting("Port")
	return if type(saved) == "number" then saved else DEFAULT_PORT
end

local function log(message: string)
	print("[Umbilical] " .. message)
end

-- Widget ----------------------------------------------------------------------------------------------------------

local toolbar = pluginObject:CreateToolbar("Umbilical")
local button = toolbar:CreateButton("Status", "Umbilical sync status", "")
button.ClickableWhenViewportHidden = true

local widget = pluginObject:CreateDockWidgetPluginGuiAsync(
	"UmbilicalStatus",
	DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 320, 140, 260, 110)
)
widget.Title = "Umbilical"
widget.Name = "Umbilical"

local background = Instance.new("Frame")
background.Size = UDim2.fromScale(1, 1)
background.BorderSizePixel = 0
background.Parent = widget

local text = Instance.new("TextLabel")
text.Size = UDim2.new(1, -16, 1, -44)
text.Position = UDim2.fromOffset(8, 8)
text.BackgroundTransparency = 1
text.TextXAlignment = Enum.TextXAlignment.Left
text.TextYAlignment = Enum.TextYAlignment.Top
text.TextWrapped = true
text.Font = Enum.Font.SourceSans
text.TextSize = 15
text.Parent = background

local portBox = Instance.new("TextBox")
portBox.Size = UDim2.new(0, 90, 0, 24)
portBox.Position = UDim2.new(0, 8, 1, -32)
portBox.ClearTextOnFocus = false
portBox.Font = Enum.Font.SourceSans
portBox.TextSize = 15
portBox.PlaceholderText = "port"
portBox.Parent = background

local function themeColors()
	local theme = settings().Studio.Theme :: any
	background.BackgroundColor3 = theme:GetColor(Enum.StudioStyleGuideColor.MainBackground)
	text.TextColor3 = theme:GetColor(Enum.StudioStyleGuideColor.MainText)
	portBox.BackgroundColor3 = theme:GetColor(Enum.StudioStyleGuideColor.InputFieldBackground)
	portBox.TextColor3 = theme:GetColor(Enum.StudioStyleGuideColor.MainText)
end
themeColors()
settings().Studio.ThemeChanged:Connect(themeColors)

local function render()
	local lines: { string } = {}
	if state == "disabled" then
		table.insert(lines, "Off: " .. detail)
	elseif state == "connecting" then
		table.insert(lines, `Waiting for umbilical serve on 127.0.0.1:{port()}`)
		if detail ~= "" then
			table.insert(lines, detail)
		end
	elseif state == "refused" then
		table.insert(lines, "Refused by the server: " .. detail)
	else
		table.insert(lines, `In sync with {project}, revision {revision} ({Apply.count()} instances)`)
	end
	if serverError then
		table.insert(lines, "Project error: " .. serverError)
	end
	if #lastErrors > 0 then
		table.insert(lines, `{#lastErrors} change(s) could not be applied: {lastErrors[1]}`)
	end
	text.Text = table.concat(lines, "\n")
	portBox.Text = tostring(port())
	button:SetActive(widget.Enabled)
end

local function setState(newState: State, newDetail: string?)
	state = newState
	detail = newDetail or ""
	render()
end

button.Click:Connect(function()
	widget.Enabled = not widget.Enabled
	render()
end)

-- Connection ------------------------------------------------------------------------------------------------------

local function send(message: { [string]: any })
	if socket then
		pcall(function()
			socket:Send(HttpService:JSONEncode(message))
		end)
	end
end

local function applied(newRevision: number, errors: { string })
	revision = newRevision
	lastErrors = errors
	for _, err in errors do
		log(err)
	end
	send({ type = "ack", revision = newRevision, errors = errors })
	render()
end

local function onMessage(raw: string)
	local ok, message = pcall(HttpService.JSONDecode, HttpService, raw)
	if not ok or type(message) ~= "table" then
		return
	end
	if message.type == "welcome" then
		project = message.project or "?"
		serverError = nil
		log(`connected to {message.server or "umbilical"} serving {project}`)
	elseif message.type == "refused" then
		setState("refused", message.reason)
		log("refused: " .. tostring(message.reason))
	elseif message.type == "sync" then
		applied(message.revision, Apply.sync(message.root))
		setState("connected")
	elseif message.type == "patch" then
		serverError = nil
		applied(message.revision, Apply.patch(message))
	elseif message.type == "error" then
		serverError = message.message
		log("project error: " .. tostring(message.message))
		render()
	end
end

-- One connection: returns when it closes.
local function connectOnce()
	local ok, client = pcall(function()
		return HttpService:CreateWebStreamClient(Enum.WebStreamClientType.WebSocket, {
			Url = `ws://127.0.0.1:{port()}`,
		})
	end)
	if not ok then
		setState("connecting", tostring(client))
		return
	end
	local closed = false
	local opened = false
	local started = os.clock()
	local connections = {
		client.Opened:Connect(function()
			opened = true
			socket = client
			send({
				type = "hello",
				protocol = PROTOCOL,
				client = "umbilical-plugin " .. VERSION,
				placeId = game.PlaceId,
				placeName = game.Name,
			})
		end),
		client.MessageReceived:Connect(onMessage),
		client.Error:Connect(function(_status, message)
			if state ~= "refused" then
				setState("connecting", tostring(message))
			end
			closed = true
		end),
		client.Closed:Connect(function()
			closed = true
		end),
	}
	while not closed and active do
		if not opened and os.clock() - started > 5 then
			break -- no answer: try again
		end
		task.wait(0.2)
	end
	for _, connection in connections do
		connection:Disconnect()
	end
	socket = nil
	pcall(client.Close, client)
	if state == "connected" then
		log("disconnected; reconnecting")
		setState("connecting")
	end
end

portBox.FocusLost:Connect(function()
	local value = tonumber(portBox.Text)
	if value and value ~= port() then
		pluginObject:SetSetting("Port", value)
		if socket then
			pcall(socket.Close, socket)
		end
	end
	render()
end)

workspace:GetAttributeChangedSignal("UmbilicalPort"):Connect(function()
	if socket then
		pcall(socket.Close, socket)
	end
	render()
end)

pluginObject.Unloading:Connect(function()
	active = false
	if socket then
		pcall(socket.Close, socket)
	end
end)

if game.PlaceId ~= 0 then
	-- Syncing files into a published place could overwrite work there: local place files only.
	setState(
		"disabled",
		`this is a published place (PlaceId {game.PlaceId}); Umbilical syncs local places only`
	)
	return
end

setState("connecting")
task.spawn(function()
	while active do
		connectOnce()
		if not active then
			break
		end
		task.wait(if state == "refused" then REFUSED_RETRY_SECONDS else RETRY_SECONDS)
	end
end)
