--!strict
-- Native Roblox Studio (Next-Gen Foundation) DockWidget UI and theme-aware toolbar button for Umbilical.
-- Uses BuilderSans typography, flat surface hierarchy separated by 1px hairline dividers, Properties-style
-- key-value rows, and responsive layout switching across Narrow Sidebar, Floating, and Wide Bottom Dock sizes
-- via UIListLayout + UIFlexItem + AutomaticSize + ScrollingFrame.

local UI = {}

export type State = "disabled" | "connecting" | "connected" | "busy" | "refused" | "paused"

export type HistoryEntry = {
	revision: number,
	kind: string,
	time: string,
	added: number,
	updated: number,
	removed: number,
	latencyMs: number,
	errors: number,
	paths: { string },
}

export type ErrorItem = {
	kind: "apply" | "rebuild" | "server",
	path: string?,
	message: string,
}

export type ViewModel = {
	version: string,
	state: State,
	detail: string,
	project: string,
	revision: number,
	instances: number,
	logsCount: number,
	lastSyncTime: string?,
	lastSyncLatencyMs: number?,
	port: number,
	portPinned: boolean,
	placeId: number,
	paused: boolean,
	pendingRevisions: number,
	serverError: string?,
	lastErrors: { string },
	errorItems: { ErrorItem },
	history: { HistoryEntry },
	activity: { { time: string, level: string, text: string } },
}

export type Callbacks = {
	onPortChanged: (port: number) -> (),
	onUnpinPort: () -> (),
	onInvalidPort: (raw: string) -> (),
	onReconnect: () -> (),
	onTogglePause: () -> (),
	onSetSyncDisabled: (disabled: boolean) -> (),
	onSelectInstance: (path: string) -> (),
	onClearActivity: () -> (),
}

export type Handle = {
	render: (vm: ViewModel) -> (),
	setOpen: (open: boolean) -> (),
	destroy: () -> (),
}

local ICON_DARK = "rbxasset://textures/Umbilical/icon-dark.png"
local ICON_LIGHT = "rbxasset://textures/Umbilical/icon-light.png"

local FONT_REGULAR = Font.new("rbxasset://fonts/families/BuilderSans.json", Enum.FontWeight.Regular)
local FONT_MEDIUM = Font.new("rbxasset://fonts/families/BuilderSans.json", Enum.FontWeight.Medium)
local FONT_BOLD = Font.new("rbxasset://fonts/families/BuilderSans.json", Enum.FontWeight.Bold)
local FONT_MONO = Font.fromEnum(Enum.Font.RobotoMono)

-- Studio Foundation semantic accents (calibrated for Dark and Light contrast).
local STATUS_DARK: { [string]: { label: string, color: Color3 } } = {
	connected = { label = "In Sync", color = Color3.fromRGB(52, 211, 153) },
	busy = { label = "Running", color = Color3.fromRGB(96, 165, 250) },
	paused = { label = "Paused", color = Color3.fromRGB(251, 191, 36) },
	connecting = { label = "Waiting", color = Color3.fromRGB(251, 191, 36) },
	refused = { label = "Refused", color = Color3.fromRGB(248, 113, 113) },
	disabled = { label = "Off", color = Color3.fromRGB(148, 163, 184) },
}

local STATUS_LIGHT: { [string]: { label: string, color: Color3 } } = {
	connected = { label = "In Sync", color = Color3.fromRGB(16, 138, 86) },
	busy = { label = "Running", color = Color3.fromRGB(37, 99, 235) },
	paused = { label = "Paused", color = Color3.fromRGB(194, 110, 10) },
	connecting = { label = "Waiting", color = Color3.fromRGB(194, 110, 10) },
	refused = { label = "Refused", color = Color3.fromRGB(210, 48, 48) },
	disabled = { label = "Off", color = Color3.fromRGB(100, 116, 139) },
}

local FOCUS_RING_COLOR = Color3.fromRGB(59, 130, 246)

local function corner(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function stroke(parent: Instance, thickness: number): UIStroke
	local s = Instance.new("UIStroke")
	s.Thickness = thickness
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
	return s
end

local function padding(parent: Instance, top: number, right: number, bottom: number, left: number): UIPadding
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, top)
	p.PaddingRight = UDim.new(0, right)
	p.PaddingBottom = UDim.new(0, bottom)
	p.PaddingLeft = UDim.new(0, left)
	p.Parent = parent
	return p
end

local function flex(parent: Instance, mode: Enum.UIFlexMode): UIFlexItem
	local f = Instance.new("UIFlexItem")
	f.FlexMode = mode
	f.Parent = parent
	return f
end

local function divider(parent: Instance, order: number, vertical: boolean?): Frame
	local d = Instance.new("Frame")
	d.Name = if vertical then "VDivider" else "Divider"
	d.LayoutOrder = order
	d.Size = if vertical then UDim2.new(0, 1, 1, 0) else UDim2.new(1, 0, 0, 1)
	d.BorderSizePixel = 0
	d.Parent = parent
	flex(d, Enum.UIFlexMode.None)
	return d
end

local function createInspectorRow(
	parent: Instance,
	name: string,
	caption: string,
	order: number
): (Frame, TextLabel, Frame)
	local row = Instance.new("Frame")
	row.Name = name
	row.LayoutOrder = order
	row.Size = UDim2.new(1, 0, 0, 26)
	row.BackgroundTransparency = 1
	row.ClipsDescendants = true
	row.Parent = parent
	padding(row, 0, 12, 0, 12)

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	rowLayout.Padding = UDim.new(0, 8)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Parent = row

	local keyLabel = Instance.new("TextLabel")
	keyLabel.Name = "Key"
	keyLabel.LayoutOrder = 1
	keyLabel.Size = UDim2.new(0, 74, 1, 0)
	keyLabel.BackgroundTransparency = 1
	keyLabel.FontFace = FONT_REGULAR
	keyLabel.TextSize = 12
	keyLabel.TextXAlignment = Enum.TextXAlignment.Left
	keyLabel.TextTruncate = Enum.TextTruncate.AtEnd
	keyLabel.Text = caption
	keyLabel.Parent = row
	flex(keyLabel, Enum.UIFlexMode.None)

	local valHolder = Instance.new("Frame")
	valHolder.Name = "Value"
	valHolder.LayoutOrder = 2
	valHolder.Size = UDim2.new(0, 0, 1, 0)
	valHolder.BackgroundTransparency = 1
	valHolder.ClipsDescendants = true
	valHolder.Parent = row
	flex(valHolder, Enum.UIFlexMode.Fill)

	return row, keyLabel, valHolder
end

local function isDarkTheme(): boolean
	local theme = settings().Studio.Theme :: any
	local bg = theme:GetColor(Enum.StudioStyleGuideColor.MainBackground)
	return (bg.R * 0.299 + bg.G * 0.587 + bg.B * 0.114) < 0.5
end

function UI.create(pluginObject: Plugin, callbacks: Callbacks): Handle
	local initialIcon = if isDarkTheme() then ICON_DARK else ICON_LIGHT
	local toolbar = pluginObject:CreateToolbar("Umbilical")
	local button = toolbar:CreateButton(
		"Umbilical",
		"Open Umbilical sync status and telemetry",
		initialIcon,
		"Umbilical"
	)
	button.ClickableWhenViewportHidden = true

	local widget = pluginObject:CreateDockWidgetPluginGuiAsync(
		"UmbilicalStatusV3",
		DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 316, 336, 200, 160)
	)
	widget.Title = "Umbilical"
	widget.Name = "Umbilical"

	-- Root container (flat native Studio surface)
	local root = Instance.new("Frame")
	root.Name = "Root"
	root.Size = UDim2.fromScale(1, 1)
	root.BorderSizePixel = 0
	root.ClipsDescendants = true
	root.Parent = widget

	local rootLayout = Instance.new("UIListLayout")
	rootLayout.FillDirection = Enum.FillDirection.Vertical
	rootLayout.Padding = UDim.new(0, 0)
	rootLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rootLayout.Parent = root

	-- 1. Top Toolbar / Status Header (40px, native Studio panel header bar) ---------------------------------------
	local header = Instance.new("Frame")
	header.Name = "Header"
	header.LayoutOrder = 1
	header.Size = UDim2.new(1, 0, 0, 40)
	header.BorderSizePixel = 0
	header.ClipsDescendants = true
	header.Parent = root
	flex(header, Enum.UIFlexMode.None)
	padding(header, 0, 10, 0, 12)

	local headerLayout = Instance.new("UIListLayout")
	headerLayout.FillDirection = Enum.FillDirection.Horizontal
	headerLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	headerLayout.Padding = UDim.new(0, 8)
	headerLayout.SortOrder = Enum.SortOrder.LayoutOrder
	headerLayout.Parent = header

	local iconImage = Instance.new("ImageLabel")
	iconImage.Name = "Icon"
	iconImage.LayoutOrder = 1
	iconImage.Size = UDim2.fromOffset(18, 18)
	iconImage.BackgroundTransparency = 1
	iconImage.Image = initialIcon
	iconImage.ScaleType = Enum.ScaleType.Fit
	iconImage.Parent = header
	flex(iconImage, Enum.UIFlexMode.None)

	local headerTitleGroup = Instance.new("Frame")
	headerTitleGroup.Name = "TitleGroup"
	headerTitleGroup.LayoutOrder = 2
	headerTitleGroup.Size = UDim2.new(0, 0, 1, 0)
	headerTitleGroup.BackgroundTransparency = 1
	headerTitleGroup.ClipsDescendants = true
	headerTitleGroup.Parent = header
	flex(headerTitleGroup, Enum.UIFlexMode.Fill)

	local titleGroupLayout = Instance.new("UIListLayout")
	titleGroupLayout.FillDirection = Enum.FillDirection.Horizontal
	titleGroupLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	titleGroupLayout.Padding = UDim.new(0, 6)
	titleGroupLayout.SortOrder = Enum.SortOrder.LayoutOrder
	titleGroupLayout.Parent = headerTitleGroup

	local statusDot = Instance.new("Frame")
	statusDot.Name = "StatusDot"
	statusDot.LayoutOrder = 1
	statusDot.Size = UDim2.fromOffset(8, 8)
	statusDot.BorderSizePixel = 0
	statusDot.Parent = headerTitleGroup
	corner(statusDot, 4)
	flex(statusDot, Enum.UIFlexMode.None)

	local projectTitle = Instance.new("TextLabel")
	projectTitle.Name = "ProjectTitle"
	projectTitle.LayoutOrder = 2
	projectTitle.Size = UDim2.new(0, 0, 1, 0)
	projectTitle.BackgroundTransparency = 1
	projectTitle.FontFace = FONT_BOLD
	projectTitle.TextSize = 13
	projectTitle.TextXAlignment = Enum.TextXAlignment.Left
	projectTitle.TextTruncate = Enum.TextTruncate.AtEnd
	projectTitle.Text = "Umbilical"
	projectTitle.Parent = headerTitleGroup
	flex(projectTitle, Enum.UIFlexMode.Fill)

	local versionBadge = Instance.new("TextLabel")
	versionBadge.Name = "Version"
	versionBadge.LayoutOrder = 3
	versionBadge.AutomaticSize = Enum.AutomaticSize.X
	versionBadge.Size = UDim2.new(0, 0, 1, 0)
	versionBadge.BackgroundTransparency = 1
	versionBadge.FontFace = FONT_MONO
	versionBadge.TextSize = 11
	versionBadge.Text = "0.5.0"
	versionBadge.Parent = header
	flex(versionBadge, Enum.UIFlexMode.None)

	local reconnectBtn = Instance.new("TextButton")
	reconnectBtn.Name = "Reconnect"
	reconnectBtn.LayoutOrder = 4
	reconnectBtn.Size = UDim2.fromOffset(76, 24)
	reconnectBtn.BorderSizePixel = 0
	reconnectBtn.AutoButtonColor = false
	reconnectBtn.FontFace = FONT_MEDIUM
	reconnectBtn.TextSize = 12
	reconnectBtn.Text = "Reconnect"
	reconnectBtn.Parent = header
	corner(reconnectBtn, 4)
	local reconnectStroke = stroke(reconnectBtn, 1)
	flex(reconnectBtn, Enum.UIFlexMode.None)

	local headerDivider = divider(root, 2, false)

	-- 2. Responsive Body (Vertical stack when floating/sidebar; Horizontal split when wide & short) --------------
	local body = Instance.new("Frame")
	body.Name = "Body"
	body.LayoutOrder = 3
	body.Size = UDim2.new(1, 0, 0, 0)
	body.BackgroundTransparency = 1
	body.ClipsDescendants = true
	body.Parent = root
	flex(body, Enum.UIFlexMode.Fill)

	local bodyLayout = Instance.new("UIListLayout")
	bodyLayout.FillDirection = Enum.FillDirection.Vertical
	bodyLayout.Padding = UDim.new(0, 0)
	bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
	bodyLayout.Parent = body

	-- 2A. Inspector Pane (Diagnostics banner + Properties-style rows) ---------------------------------------------
	local inspectorPane = Instance.new("ScrollingFrame")
	inspectorPane.Name = "InspectorPane"
	inspectorPane.LayoutOrder = 1
	inspectorPane.Size = UDim2.new(1, 0, 0, 0)
	inspectorPane.AutomaticSize = Enum.AutomaticSize.Y
	inspectorPane.AutomaticCanvasSize = Enum.AutomaticSize.Y
	inspectorPane.CanvasSize = UDim2.fromOffset(0, 0)
	inspectorPane.BackgroundTransparency = 1
	inspectorPane.BorderSizePixel = 0
	inspectorPane.ClipsDescendants = true
	inspectorPane.ScrollBarThickness = 4
	inspectorPane.ScrollingDirection = Enum.ScrollingDirection.Y
	inspectorPane.Parent = body
	local inspectorFlex = flex(inspectorPane, Enum.UIFlexMode.None)
	local inspectorConstraint = Instance.new("UISizeConstraint")
	inspectorConstraint.MaxSize = Vector2.new(math.huge, 190)
	inspectorConstraint.Parent = inspectorPane

	local inspectorLayout = Instance.new("UIListLayout")
	inspectorLayout.FillDirection = Enum.FillDirection.Vertical
	inspectorLayout.Padding = UDim.new(0, 0)
	inspectorLayout.SortOrder = Enum.SortOrder.LayoutOrder
	inspectorLayout.Parent = inspectorPane

	-- Diagnostics strip (flat, full-bleed callout with 3px accent bar; shown only on error/warning/disabled)
	local banner = Instance.new("Frame")
	banner.Name = "Diagnostics"
	banner.LayoutOrder = 1
	banner.Size = UDim2.new(1, 0, 0, 0)
	banner.AutomaticSize = Enum.AutomaticSize.Y
	banner.BorderSizePixel = 0
	banner.ClipsDescendants = true
	banner.Visible = false
	banner.Parent = inspectorPane

	local bannerAccent = Instance.new("Frame")
	bannerAccent.Name = "Accent"
	bannerAccent.Size = UDim2.new(0, 3, 1, 0)
	bannerAccent.BorderSizePixel = 0
	bannerAccent.Parent = banner

	local bannerText = Instance.new("TextLabel")
	bannerText.Name = "Message"
	bannerText.Size = UDim2.new(1, -15, 0, 0)
	bannerText.Position = UDim2.fromOffset(12, 0)
	bannerText.AutomaticSize = Enum.AutomaticSize.Y
	bannerText.BackgroundTransparency = 1
	bannerText.FontFace = FONT_REGULAR
	bannerText.TextSize = 12
	bannerText.LineHeight = 1.2
	bannerText.TextXAlignment = Enum.TextXAlignment.Left
	bannerText.TextYAlignment = Enum.TextYAlignment.Top
	bannerText.TextWrapped = true
	bannerText.Parent = banner
	padding(bannerText, 7, 8, 7, 0)

	local bannerDivider = divider(inspectorPane, 2, false)
	bannerDivider.Visible = false

	-- Properties-style section header
	local syncSectionHeader = Instance.new("Frame")
	syncSectionHeader.Name = "SyncHeader"
	syncSectionHeader.LayoutOrder = 3
	syncSectionHeader.Size = UDim2.new(1, 0, 0, 24)
	syncSectionHeader.BorderSizePixel = 0
	syncSectionHeader.Parent = inspectorPane
	padding(syncSectionHeader, 0, 12, 0, 12)

	local syncSectionTitle = Instance.new("TextLabel")
	syncSectionTitle.Size = UDim2.fromScale(1, 1)
	syncSectionTitle.BackgroundTransparency = 1
	syncSectionTitle.FontFace = FONT_BOLD
	syncSectionTitle.TextSize = 11
	syncSectionTitle.TextXAlignment = Enum.TextXAlignment.Left
	syncSectionTitle.Text = "CONNECTION"
	syncSectionTitle.Parent = syncSectionHeader

	local rowsContainer = Instance.new("Frame")
	rowsContainer.Name = "Rows"
	rowsContainer.LayoutOrder = 4
	rowsContainer.Size = UDim2.new(1, 0, 0, 0)
	rowsContainer.AutomaticSize = Enum.AutomaticSize.Y
	rowsContainer.BackgroundTransparency = 1
	rowsContainer.Parent = inspectorPane
	padding(rowsContainer, 4, 0, 6, 0)

	local rowsLayout = Instance.new("UIListLayout")
	rowsLayout.FillDirection = Enum.FillDirection.Vertical
	rowsLayout.Padding = UDim.new(0, 2)
	rowsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowsLayout.Parent = rowsContainer

	-- Row 1: Status
	local _, statusKey, statusValHolder = createInspectorRow(rowsContainer, "StatusRow", "Status", 1)
	local statusValue = Instance.new("TextLabel")
	statusValue.Name = "StatusValue"
	statusValue.Size = UDim2.fromScale(1, 1)
	statusValue.BackgroundTransparency = 1
	statusValue.FontFace = FONT_MEDIUM
	statusValue.TextSize = 12
	statusValue.TextXAlignment = Enum.TextXAlignment.Left
	statusValue.TextTruncate = Enum.TextTruncate.AtEnd
	statusValue.Text = "Waiting"
	statusValue.Parent = statusValHolder

	-- Row 2: Server / Port (inline native TextBox + optional Pinned indicator)
	local _, portKey, portValHolder = createInspectorRow(rowsContainer, "PortRow", "Server", 2)
	local portRowLayout = Instance.new("UIListLayout")
	portRowLayout.FillDirection = Enum.FillDirection.Horizontal
	portRowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	portRowLayout.Padding = UDim.new(0, 5)
	portRowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	portRowLayout.Parent = portValHolder

	local hostPrefix = Instance.new("TextLabel")
	hostPrefix.Name = "HostPrefix"
	hostPrefix.LayoutOrder = 1
	hostPrefix.AutomaticSize = Enum.AutomaticSize.X
	hostPrefix.Size = UDim2.new(0, 0, 1, 0)
	hostPrefix.BackgroundTransparency = 1
	hostPrefix.FontFace = FONT_MONO
	hostPrefix.TextSize = 12
	hostPrefix.Text = "127.0.0.1:"
	hostPrefix.Parent = portValHolder
	flex(hostPrefix, Enum.UIFlexMode.None)

	local portBox = Instance.new("TextBox")
	portBox.Name = "PortInput"
	portBox.LayoutOrder = 2
	portBox.Size = UDim2.fromOffset(58, 22)
	portBox.ClearTextOnFocus = false
	portBox.BorderSizePixel = 0
	portBox.FontFace = FONT_MONO
	portBox.TextSize = 12
	portBox.Text = "34873"
	portBox.PlaceholderText = "34873"
	portBox.Parent = portValHolder
	corner(portBox, 4)
	local portStroke = stroke(portBox, 1)
	flex(portBox, Enum.UIFlexMode.None)

	local pinnedLabel = Instance.new("TextLabel")
	pinnedLabel.Name = "Pinned"
	pinnedLabel.LayoutOrder = 3
	pinnedLabel.AutomaticSize = Enum.AutomaticSize.X
	pinnedLabel.Size = UDim2.new(0, 0, 1, 0)
	pinnedLabel.BackgroundTransparency = 1
	pinnedLabel.FontFace = FONT_MEDIUM
	pinnedLabel.TextSize = 11
	pinnedLabel.Text = "Pinned"
	pinnedLabel.Visible = false
	pinnedLabel.Parent = portValHolder
	flex(pinnedLabel, Enum.UIFlexMode.None)

	local unpinBtn = Instance.new("TextButton")
	unpinBtn.Name = "Unpin"
	unpinBtn.LayoutOrder = 4
	unpinBtn.AutomaticSize = Enum.AutomaticSize.X
	unpinBtn.Size = UDim2.fromOffset(0, 20)
	unpinBtn.BorderSizePixel = 0
	unpinBtn.AutoButtonColor = false
	unpinBtn.FontFace = FONT_MEDIUM
	unpinBtn.TextSize = 11
	unpinBtn.Text = "Unpin"
	unpinBtn.Visible = false
	unpinBtn.Parent = portValHolder
	corner(unpinBtn, 4)
	local unpinStroke = stroke(unpinBtn, 1)
	padding(unpinBtn, 0, 6, 0, 6)
	flex(unpinBtn, Enum.UIFlexMode.None)

	local pinHintRow = Instance.new("Frame")
	pinHintRow.Name = "PinHintRow"
	pinHintRow.LayoutOrder = 3
	pinHintRow.Size = UDim2.new(1, 0, 0, 0)
	pinHintRow.AutomaticSize = Enum.AutomaticSize.Y
	pinHintRow.BackgroundTransparency = 1
	pinHintRow.Visible = false
	pinHintRow.Parent = rowsContainer
	padding(pinHintRow, 0, 12, 2, 12)

	local pinHintLabel = Instance.new("TextLabel")
	pinHintLabel.Name = "PinHint"
	pinHintLabel.Size = UDim2.new(1, 0, 0, 0)
	pinHintLabel.AutomaticSize = Enum.AutomaticSize.Y
	pinHintLabel.BackgroundTransparency = 1
	pinHintLabel.FontFace = FONT_REGULAR
	pinHintLabel.TextSize = 11
	pinHintLabel.TextWrapped = true
	pinHintLabel.TextXAlignment = Enum.TextXAlignment.Left
	pinHintLabel.Text = "Pinned by Workspace.UmbilicalPort. Click Unpin or clear the attribute to edit."
	pinHintLabel.Parent = pinHintRow

	local portErrorRow = Instance.new("Frame")
	portErrorRow.Name = "PortErrorRow"
	portErrorRow.LayoutOrder = 4
	portErrorRow.Size = UDim2.new(1, 0, 0, 0)
	portErrorRow.AutomaticSize = Enum.AutomaticSize.Y
	portErrorRow.BackgroundTransparency = 1
	portErrorRow.Visible = false
	portErrorRow.Parent = rowsContainer
	padding(portErrorRow, 0, 12, 2, 12)

	local portErrorLabel = Instance.new("TextLabel")
	portErrorLabel.Name = "PortErrorLabel"
	portErrorLabel.Size = UDim2.new(1, 0, 0, 0)
	portErrorLabel.AutomaticSize = Enum.AutomaticSize.Y
	portErrorLabel.BackgroundTransparency = 1
	portErrorLabel.FontFace = FONT_REGULAR
	portErrorLabel.TextSize = 11
	portErrorLabel.TextWrapped = true
	portErrorLabel.TextXAlignment = Enum.TextXAlignment.Left
	portErrorLabel.Text = "Enter a port between 1024 and 65535."
	portErrorLabel.Parent = portErrorRow

	-- Row 3: Telemetry (clean inline summary instead of SaaS KPI cards)
	local _, telemetryKey, telemetryValHolder = createInspectorRow(rowsContainer, "TelemetryRow", "Tree", 5)
	local telemetryValue = Instance.new("TextLabel")
	telemetryValue.Name = "TelemetryValue"
	telemetryValue.Size = UDim2.fromScale(1, 1)
	telemetryValue.BackgroundTransparency = 1
	telemetryValue.FontFace = FONT_REGULAR
	telemetryValue.TextSize = 12
	telemetryValue.TextXAlignment = Enum.TextXAlignment.Left
	telemetryValue.TextTruncate = Enum.TextTruncate.AtEnd
	telemetryValue.Text = "—"
	telemetryValue.Parent = telemetryValHolder

	-- Row 4: Last sync timestamp and apply latency
	local _, lastSyncKey, lastSyncValHolder = createInspectorRow(rowsContainer, "LastSyncRow", "Last sync", 6)
	local lastSyncValue = Instance.new("TextLabel")
	lastSyncValue.Name = "LastSyncValue"
	lastSyncValue.Size = UDim2.fromScale(1, 1)
	lastSyncValue.BackgroundTransparency = 1
	lastSyncValue.FontFace = FONT_REGULAR
	lastSyncValue.TextSize = 12
	lastSyncValue.TextXAlignment = Enum.TextXAlignment.Left
	lastSyncValue.TextTruncate = Enum.TextTruncate.AtEnd
	lastSyncValue.Text = "—"
	lastSyncValue.Parent = lastSyncValHolder

	-- Row 5: Session Actions (Pause/Resume + Disable/Enable Sync for this place)
	local actionsRow = Instance.new("Frame")
	actionsRow.Name = "ActionsRow"
	actionsRow.LayoutOrder = 7
	actionsRow.Size = UDim2.new(1, 0, 0, 28)
	actionsRow.BackgroundTransparency = 1
	actionsRow.Parent = rowsContainer
	padding(actionsRow, 2, 12, 2, 12)

	local actionsLayout = Instance.new("UIListLayout")
	actionsLayout.FillDirection = Enum.FillDirection.Horizontal
	actionsLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	actionsLayout.Padding = UDim.new(0, 6)
	actionsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	actionsLayout.Parent = actionsRow

	local pauseBtn = Instance.new("TextButton")
	pauseBtn.Name = "PauseBtn"
	pauseBtn.LayoutOrder = 1
	pauseBtn.AutomaticSize = Enum.AutomaticSize.X
	pauseBtn.Size = UDim2.fromOffset(0, 22)
	pauseBtn.BorderSizePixel = 0
	pauseBtn.AutoButtonColor = false
	pauseBtn.FontFace = FONT_MEDIUM
	pauseBtn.TextSize = 11
	pauseBtn.Text = "Pause"
	pauseBtn.Parent = actionsRow
	corner(pauseBtn, 4)
	local pauseStroke = stroke(pauseBtn, 1)
	padding(pauseBtn, 0, 8, 0, 8)
	flex(pauseBtn, Enum.UIFlexMode.None)

	local disableBtn = Instance.new("TextButton")
	disableBtn.Name = "DisableBtn"
	disableBtn.LayoutOrder = 2
	disableBtn.AutomaticSize = Enum.AutomaticSize.X
	disableBtn.Size = UDim2.fromOffset(0, 22)
	disableBtn.BorderSizePixel = 0
	disableBtn.AutoButtonColor = false
	disableBtn.FontFace = FONT_MEDIUM
	disableBtn.TextSize = 11
	disableBtn.Text = "Disable Sync"
	disableBtn.Parent = actionsRow
	corner(disableBtn, 4)
	local disableStroke = stroke(disableBtn, 1)
	padding(disableBtn, 0, 8, 0, 8)
	flex(disableBtn, Enum.UIFlexMode.None)

	-- Inline confirmation row for Disable Sync
	local disableConfirmRow = Instance.new("Frame")
	disableConfirmRow.Name = "DisableConfirmRow"
	disableConfirmRow.LayoutOrder = 8
	disableConfirmRow.Size = UDim2.new(1, 0, 0, 0)
	disableConfirmRow.AutomaticSize = Enum.AutomaticSize.Y
	disableConfirmRow.BackgroundTransparency = 1
	disableConfirmRow.Visible = false
	disableConfirmRow.Parent = rowsContainer
	padding(disableConfirmRow, 2, 12, 4, 12)

	local confirmLayout = Instance.new("UIListLayout")
	confirmLayout.FillDirection = Enum.FillDirection.Horizontal
	confirmLayout.Wraps = true
	confirmLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	confirmLayout.Padding = UDim.new(0, 6)
	confirmLayout.SortOrder = Enum.SortOrder.LayoutOrder
	confirmLayout.Parent = disableConfirmRow

	local confirmLabel = Instance.new("TextLabel")
	confirmLabel.Name = "ConfirmLabel"
	confirmLabel.LayoutOrder = 1
	confirmLabel.AutomaticSize = Enum.AutomaticSize.XY
	confirmLabel.Size = UDim2.fromOffset(0, 20)
	confirmLabel.BackgroundTransparency = 1
	confirmLabel.FontFace = FONT_REGULAR
	confirmLabel.TextSize = 11
	confirmLabel.Text = "Disable sync for this place?"
	confirmLabel.Parent = disableConfirmRow

	local confirmDisableBtn = Instance.new("TextButton")
	confirmDisableBtn.Name = "ConfirmDisable"
	confirmDisableBtn.LayoutOrder = 2
	confirmDisableBtn.AutomaticSize = Enum.AutomaticSize.X
	confirmDisableBtn.Size = UDim2.fromOffset(0, 20)
	confirmDisableBtn.BorderSizePixel = 0
	confirmDisableBtn.AutoButtonColor = false
	confirmDisableBtn.FontFace = FONT_MEDIUM
	confirmDisableBtn.TextSize = 11
	confirmDisableBtn.Text = "Confirm"
	confirmDisableBtn.Parent = disableConfirmRow
	corner(confirmDisableBtn, 4)
	local confirmDisableStroke = stroke(confirmDisableBtn, 1)
	padding(confirmDisableBtn, 0, 7, 0, 7)

	local cancelDisableBtn = Instance.new("TextButton")
	cancelDisableBtn.Name = "CancelDisable"
	cancelDisableBtn.LayoutOrder = 3
	cancelDisableBtn.AutomaticSize = Enum.AutomaticSize.X
	cancelDisableBtn.Size = UDim2.fromOffset(0, 20)
	cancelDisableBtn.BorderSizePixel = 0
	cancelDisableBtn.AutoButtonColor = false
	cancelDisableBtn.FontFace = FONT_MEDIUM
	cancelDisableBtn.TextSize = 11
	cancelDisableBtn.Text = "Cancel"
	cancelDisableBtn.Parent = disableConfirmRow
	corner(cancelDisableBtn, 4)
	local cancelDisableStroke = stroke(cancelDisableBtn, 1)
	padding(cancelDisableBtn, 0, 7, 0, 7)

	local paneDivider = divider(body, 2, false)
	paneDivider.Name = "PaneDivider"

	-- 2B. Telemetry Tabs Pane (Activity | History | Errors) ------------------------------------------------------
	local activityPane = Instance.new("Frame")
	activityPane.Name = "ActivityPane"
	activityPane.LayoutOrder = 3
	activityPane.Size = UDim2.new(1, 0, 0, 0)
	activityPane.BackgroundTransparency = 1
	activityPane.ClipsDescendants = true
	activityPane.Parent = body
	flex(activityPane, Enum.UIFlexMode.Fill)

	local activityPaneLayout = Instance.new("UIListLayout")
	activityPaneLayout.FillDirection = Enum.FillDirection.Vertical
	activityPaneLayout.Padding = UDim.new(0, 0)
	activityPaneLayout.SortOrder = Enum.SortOrder.LayoutOrder
	activityPaneLayout.Parent = activityPane

	local activityHeader = Instance.new("Frame")
	activityHeader.Name = "ActivityHeader"
	activityHeader.LayoutOrder = 1
	activityHeader.Size = UDim2.new(1, 0, 0, 26)
	activityHeader.BorderSizePixel = 0
	activityHeader.Parent = activityPane
	padding(activityHeader, 0, 10, 0, 10)
	flex(activityHeader, Enum.UIFlexMode.None)

	local tabBar = Instance.new("Frame")
	tabBar.Name = "TabBar"
	tabBar.Size = UDim2.new(1, -40, 1, 0)
	tabBar.BackgroundTransparency = 1
	tabBar.Parent = activityHeader

	local tabBarLayout = Instance.new("UIListLayout")
	tabBarLayout.FillDirection = Enum.FillDirection.Horizontal
	tabBarLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	tabBarLayout.Padding = UDim.new(0, 4)
	tabBarLayout.SortOrder = Enum.SortOrder.LayoutOrder
	tabBarLayout.Parent = tabBar

	local function createTabButton(name: string, text: string, order: number): TextButton
		local btn = Instance.new("TextButton")
		btn.Name = name
		btn.LayoutOrder = order
		btn.AutomaticSize = Enum.AutomaticSize.X
		btn.Size = UDim2.fromOffset(0, 20)
		btn.BorderSizePixel = 0
		btn.AutoButtonColor = false
		btn.FontFace = FONT_MEDIUM
		btn.TextSize = 11
		btn.Text = text
		btn.Parent = tabBar
		corner(btn, 4)
		padding(btn, 0, 6, 0, 6)
		return btn
	end

	local tabActivityBtn = createTabButton("TabActivity", "Activity", 1)
	local tabHistoryBtn = createTabButton("TabHistory", "History", 2)
	local tabErrorsBtn = createTabButton("TabErrors", "Errors", 3)

	local activityRight = Instance.new("Frame")
	activityRight.Name = "Right"
	activityRight.AnchorPoint = Vector2.new(1, 0)
	activityRight.Position = UDim2.fromScale(1, 0)
	activityRight.AutomaticSize = Enum.AutomaticSize.X
	activityRight.Size = UDim2.new(0, 0, 1, 0)
	activityRight.BackgroundTransparency = 1
	activityRight.Parent = activityHeader

	local activityRightLayout = Instance.new("UIListLayout")
	activityRightLayout.FillDirection = Enum.FillDirection.Horizontal
	activityRightLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	activityRightLayout.Padding = UDim.new(0, 6)
	activityRightLayout.SortOrder = Enum.SortOrder.LayoutOrder
	activityRightLayout.Parent = activityRight

	local clearBtn = Instance.new("TextButton")
	clearBtn.Name = "Clear"
	clearBtn.LayoutOrder = 1
	clearBtn.AutomaticSize = Enum.AutomaticSize.X
	clearBtn.Size = UDim2.new(0, 0, 1, 0)
	clearBtn.BackgroundTransparency = 1
	clearBtn.BorderSizePixel = 0
	clearBtn.FontFace = FONT_MEDIUM
	clearBtn.TextSize = 11
	clearBtn.Text = "Clear"
	clearBtn.Visible = false
	clearBtn.Parent = activityRight

	local activityScroll = Instance.new("ScrollingFrame")
	activityScroll.Name = "ActivityScroll"
	activityScroll.LayoutOrder = 2
	activityScroll.Size = UDim2.new(1, 0, 0, 0)
	activityScroll.BackgroundTransparency = 1
	activityScroll.BorderSizePixel = 0
	activityScroll.ClipsDescendants = true
	activityScroll.ScrollBarThickness = 4
	activityScroll.ScrollBarImageTransparency = 0.35
	activityScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	activityScroll.CanvasSize = UDim2.fromOffset(0, 0)
	activityScroll.ScrollingDirection = Enum.ScrollingDirection.Y
	activityScroll.Parent = activityPane
	padding(activityScroll, 4, 8, 6, 12)
	flex(activityScroll, Enum.UIFlexMode.Fill)

	local function createListContainer(name: string): Frame
		local f = Instance.new("Frame")
		f.Name = name
		f.Size = UDim2.new(1, 0, 0, 0)
		f.AutomaticSize = Enum.AutomaticSize.Y
		f.BackgroundTransparency = 1
		f.Parent = activityScroll
		local l = Instance.new("UIListLayout")
		l.FillDirection = Enum.FillDirection.Vertical
		l.Padding = UDim.new(0, 3)
		l.SortOrder = Enum.SortOrder.LayoutOrder
		l.Parent = f
		return f
	end

	local activityList = createListContainer("ActivityList")
	local historyList = createListContainer("HistoryList")
	historyList.Visible = false
	local errorsList = createListContainer("ErrorsList")
	errorsList.Visible = false

	local function createEmptyLabel(parent: Instance, name: string, text: string): TextLabel
		local lbl = Instance.new("TextLabel")
		lbl.Name = name
		lbl.LayoutOrder = 0
		lbl.Size = UDim2.new(1, 0, 0, 0)
		lbl.AutomaticSize = Enum.AutomaticSize.Y
		lbl.BackgroundTransparency = 1
		lbl.FontFace = FONT_REGULAR
		lbl.TextSize = 12
		lbl.TextWrapped = true
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Text = text
		lbl.Parent = parent
		return lbl
	end

	local activityEmpty =
		createEmptyLabel(activityList, "ActivityEmpty", "No activity yet — waiting for sync events.")
	local historyEmpty = createEmptyLabel(historyList, "HistoryEmpty", "No sync revisions yet.")
	local errorsEmpty =
		createEmptyLabel(errorsList, "ErrorsEmpty", "No errors — Studio matches project files.")

	-- Theme & interaction colors ----------------------------------------------------------------------------------
	local dark = true
	local bgColor = Color3.fromRGB(25, 26, 31)
	local headerBg = Color3.fromRGB(32, 34, 39)
	local sectionBg = Color3.fromRGB(30, 32, 37)
	local mainTextColor = Color3.fromRGB(224, 226, 232)
	local mutedTextColor = Color3.fromRGB(145, 150, 162)
	local lineDividerColor = Color3.fromRGB(52, 55, 64)
	local inputBgColor = Color3.fromRGB(38, 40, 48)
	local btnBgColor = Color3.fromRGB(48, 50, 59)
	local btnHoverColor = Color3.fromRGB(58, 61, 72)
	local hoveringReconnect = false
	local hoveringUnpin = false
	local hoveringPause = false
	local hoveringDisable = false
	local portFocused = false
	local portInvalid = false
	local currentPort = 34873
	local currentPinned = false
	local confirmingDisable = false
	local activeTab: "activity" | "history" | "errors" = "activity"
	local expandedHistory: { [string]: boolean } = {}
	local lastVm: ViewModel? = nil
	local allConnections: { RBXScriptConnection } = {}

	local function track(conn: RBXScriptConnection)
		table.insert(allConnections, conn)
	end

	local function onClick(btn: GuiButton, handler: () -> ())
		track(btn.MouseButton1Click:Connect(handler))
		track(btn:GetAttributeChangedSignal("TestClick"):Connect(function()
			if btn:GetAttribute("TestClick") ~= nil then
				btn:SetAttribute("TestClick", nil)
				handler()
			end
		end))
	end

	local allKeyLabels = { statusKey, portKey, telemetryKey, lastSyncKey }

	local function statusPalette(): { [string]: { label: string, color: Color3 } }
		return if dark then STATUS_DARK else STATUS_LIGHT
	end

	local function styleActionButton(btn: TextButton, strokeObj: UIStroke, hovered: boolean)
		btn.BackgroundColor3 = if hovered then btnHoverColor else btnBgColor
		btn.TextColor3 = mainTextColor
		strokeObj.Color = lineDividerColor
	end

	local function updateTabsVisual()
		local errCount = if lastVm then #lastVm.errorItems else 0
		local histCount = if lastVm then #lastVm.history else 0
		local actCount = if lastVm then #lastVm.activity else 0
		local size = if root.AbsoluteSize.X > 0 then root.AbsoluteSize else widget.AbsoluteSize
		local narrowTabs = size.X < 250

		tabActivityBtn.Text = if narrowTabs then `Act ({actCount})` else `Activity ({actCount})`
		tabHistoryBtn.Text = if narrowTabs then `Hist ({histCount})` else `History ({histCount})`
		tabErrorsBtn.Text = if narrowTabs then `Err ({errCount})` else `Errors ({errCount})`

		local tabs: { { key: "activity" | "history" | "errors", btn: TextButton } } = {
			{ key = "activity", btn = tabActivityBtn },
			{ key = "history", btn = tabHistoryBtn },
			{ key = "errors", btn = tabErrorsBtn },
		}
		for _, t in tabs do
			local selected = activeTab == t.key
			t.btn.BackgroundColor3 = if selected then btnBgColor else sectionBg
			t.btn.BackgroundTransparency = if selected then 0 else 1
			if t.key == "errors" and errCount > 0 then
				t.btn.TextColor3 = statusPalette()["refused"].color
			else
				t.btn.TextColor3 = if selected then mainTextColor else mutedTextColor
			end
		end

		activityList.Visible = activeTab == "activity"
		historyList.Visible = activeTab == "history"
		errorsList.Visible = activeTab == "errors"
		clearBtn.Visible = activeTab == "activity" and actCount > 0
	end

	local function applyTheme()
		local theme = settings().Studio.Theme :: any
		bgColor = theme:GetColor(Enum.StudioStyleGuideColor.MainBackground)
		headerBg = theme:GetColor(Enum.StudioStyleGuideColor.Titlebar)
		inputBgColor = theme:GetColor(Enum.StudioStyleGuideColor.InputFieldBackground)
		btnBgColor = theme:GetColor(Enum.StudioStyleGuideColor.Button)
		mainTextColor = theme:GetColor(Enum.StudioStyleGuideColor.MainText)
		dark = (bgColor.R * 0.299 + bgColor.G * 0.587 + bgColor.B * 0.114) < 0.5

		-- Studio 0.749 Dark maps SubText == MainText and Border == Titlebar, so derive crisp native
		-- secondary text, section headers, hover states, and 1px hairline dividers from the live palette.
		mutedTextColor = mainTextColor:Lerp(bgColor, if dark then 0.38 else 0.44)
		lineDividerColor = bgColor:Lerp(mainTextColor, if dark then 0.14 else 0.16)
		sectionBg = bgColor:Lerp(headerBg, if dark then 0.65 else 0.55)
		btnHoverColor = btnBgColor:Lerp(mainTextColor, if dark then 0.10 else 0.08)

		local iconUri = if dark then ICON_DARK else ICON_LIGHT
		button.Icon = iconUri
		iconImage.Image = iconUri

		root.BackgroundColor3 = bgColor
		header.BackgroundColor3 = headerBg
		syncSectionHeader.BackgroundColor3 = sectionBg
		activityHeader.BackgroundColor3 = sectionBg

		headerDivider.BackgroundColor3 = lineDividerColor
		bannerDivider.BackgroundColor3 = lineDividerColor
		paneDivider.BackgroundColor3 = lineDividerColor

		projectTitle.TextColor3 = mainTextColor
		versionBadge.TextColor3 = mutedTextColor
		syncSectionTitle.TextColor3 = mutedTextColor
		clearBtn.TextColor3 = mutedTextColor
		telemetryValue.TextColor3 = mainTextColor
		lastSyncValue.TextColor3 = mainTextColor
		hostPrefix.TextColor3 = mutedTextColor
		pinnedLabel.TextColor3 = mutedTextColor
		activityEmpty.TextColor3 = mutedTextColor
		historyEmpty.TextColor3 = mutedTextColor
		errorsEmpty.TextColor3 = mutedTextColor
		confirmLabel.TextColor3 = mutedTextColor
		portErrorLabel.TextColor3 = statusPalette()["refused"].color

		for _, lbl in allKeyLabels do
			lbl.TextColor3 = mutedTextColor
		end

		portBox.BackgroundColor3 = inputBgColor
		portBox.TextColor3 = if currentPinned then mutedTextColor else mainTextColor
		portBox.PlaceholderColor3 = mutedTextColor
		portStroke.Color = if portFocused
			then FOCUS_RING_COLOR
			elseif portInvalid then statusPalette()["refused"].color
			else lineDividerColor

		pinHintLabel.TextColor3 = mutedTextColor
		styleActionButton(unpinBtn, unpinStroke, hoveringUnpin)
		styleActionButton(reconnectBtn, reconnectStroke, hoveringReconnect)
		styleActionButton(pauseBtn, pauseStroke, hoveringPause)
		styleActionButton(disableBtn, disableStroke, hoveringDisable)
		confirmDisableBtn.BackgroundColor3 = statusPalette()["refused"].color:Lerp(bgColor, 0.72)
		confirmDisableBtn.TextColor3 = mainTextColor
		confirmDisableStroke.Color = statusPalette()["refused"].color
		styleActionButton(cancelDisableBtn, cancelDisableStroke, false)

		activityScroll.ScrollBarImageColor3 = mutedTextColor
		inspectorPane.ScrollBarImageColor3 = mutedTextColor
		updateTabsVisual()
	end

	-- Responsive layout adaptation across Narrow Sidebar, Floating, and Wide Bottom Dock --------------------------
	local function updateResponsiveLayout()
		local size = if root.Size.X.Offset > 0 and root.Size.Y.Offset > 0
			then Vector2.new(root.Size.X.Offset, root.Size.Y.Offset)
			elseif root.AbsoluteSize.X > 0 and root.AbsoluteSize.Y > 0 then root.AbsoluteSize
			else widget.AbsoluteSize
		local w = size.X
		local h = size.Y
		if w <= 0 or h <= 0 then
			return
		end

		local horizontalSplit = w >= 480 and h < 240
		local ultraNarrow = w < 235
		local compactWidth = w < 265

		-- Header adapts gracefully so nothing collides even at 200px width
		versionBadge.Visible = w >= 285
		if ultraNarrow then
			reconnectBtn.Text = "↻"
			reconnectBtn.Size = UDim2.fromOffset(26, 24)
		else
			reconnectBtn.Text = "Reconnect"
			reconnectBtn.Size = UDim2.fromOffset(76, 24)
		end

		-- Inspector label column and host prefix adapt cleanly to narrow sidebars
		local keyWidth = if ultraNarrow then 52 elseif compactWidth then 62 else 74
		for _, lbl in allKeyLabels do
			lbl.Size = UDim2.new(0, keyWidth, 1, 0)
		end
		hostPrefix.Visible = w >= 260 or horizontalSplit

		if horizontalSplit then
			bodyLayout.FillDirection = Enum.FillDirection.Horizontal
			inspectorPane.AutomaticSize = Enum.AutomaticSize.None
			inspectorPane.Size = UDim2.new(0, 260, 1, 0)
			inspectorFlex.FlexMode = Enum.UIFlexMode.None
			inspectorConstraint.MaxSize = Vector2.new(260, math.huge)

			paneDivider.Size = UDim2.new(0, 1, 1, 0)
			paneDivider.Visible = true
			activityPane.Size = UDim2.new(0, 0, 1, 0)
			activityPane.Visible = true
		else
			bodyLayout.FillDirection = Enum.FillDirection.Vertical
			inspectorPane.AutomaticSize = Enum.AutomaticSize.Y
			inspectorPane.Size = UDim2.new(1, 0, 0, 0)
			inspectorFlex.FlexMode = Enum.UIFlexMode.None
			local maxInspectorH = math.max(120, math.floor((h - 41) * 0.62))
			local inspectorH = if inspectorPane.AbsoluteSize.Y > 0
				then inspectorPane.AbsoluteSize.Y
				else inspectorLayout.AbsoluteContentSize.Y
			local remaining = h - 41 - math.min(math.max(inspectorH, 120), maxInspectorH)
			local showActivity = remaining >= 42
			activityPane.Visible = showActivity
			paneDivider.Visible = showActivity
			if showActivity then
				inspectorPane.AutomaticSize = Enum.AutomaticSize.Y
				inspectorPane.Size = UDim2.new(1, 0, 0, 0)
				inspectorFlex.FlexMode = Enum.UIFlexMode.None
				inspectorConstraint.MaxSize = Vector2.new(math.huge, maxInspectorH)
			else
				inspectorPane.AutomaticSize = Enum.AutomaticSize.None
				inspectorPane.Size = UDim2.new(1, 0, 0, 0)
				inspectorFlex.FlexMode = Enum.UIFlexMode.Fill
				inspectorConstraint.MaxSize = Vector2.new(math.huge, math.huge)
			end
			paneDivider.Size = UDim2.new(1, 0, 0, 1)
			activityPane.Size = UDim2.new(1, 0, 0, 0)
		end
		updateTabsVisual()
	end

	applyTheme()
	updateResponsiveLayout()

	local themeConn = settings().Studio.ThemeChanged:Connect(applyTheme)
	local sizeConn = widget:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateResponsiveLayout)
	local rootSizeConn = root:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateResponsiveLayout)
	track(root:GetPropertyChangedSignal("Size"):Connect(updateResponsiveLayout))

	local function parsePortText(raw: string): number?
		local trimmed = string.match(raw, "^%s*(.-)%s*$") or ""
		local withoutHost = string.match(trimmed, "^127%.0%.0%.1:(%d+)$")
			or string.match(trimmed, "^:(%d+)$")
			or trimmed
		local parsed = tonumber(withoutHost)
		if parsed and parsed >= 1024 and parsed <= 65535 and math.floor(parsed) == parsed then
			return parsed
		end
		return nil
	end

	local function commitPortInput(): boolean
		if currentPinned then
			if portBox.Text ~= tostring(currentPort) then
				portBox.Text = tostring(currentPort)
				callbacks.onInvalidPort("pinned")
			end
			portInvalid = false
			portErrorRow.Visible = false
			return false
		end
		local parsed = parsePortText(portBox.Text)
		if parsed then
			portInvalid = false
			portErrorRow.Visible = false
			portStroke.Color = lineDividerColor
			portBox.Text = tostring(parsed)
			if parsed ~= currentPort then
				callbacks.onPortChanged(parsed)
				return true
			end
			return false
		else
			local raw = portBox.Text
			portBox.Text = tostring(currentPort)
			if string.match(raw, "%S") then
				portInvalid = true
				portErrorRow.Visible = true
				portStroke.Color = statusPalette()["refused"].color
				callbacks.onInvalidPort(raw)
			else
				portInvalid = false
				portErrorRow.Visible = false
			end
			return false
		end
	end

	local clickConn = button.Click:Connect(function()
		widget.Enabled = not widget.Enabled
		button:SetActive(widget.Enabled)
		if widget.Enabled then
			updateResponsiveLayout()
		end
	end)

	local enabledConn = widget:GetPropertyChangedSignal("Enabled"):Connect(function()
		button:SetActive(widget.Enabled)
		if widget.Enabled then
			updateResponsiveLayout()
		end
	end)

	local focusGainedConn = portBox.Focused:Connect(function()
		portFocused = true
		portInvalid = false
		portErrorRow.Visible = false
		portStroke.Color = FOCUS_RING_COLOR
	end)

	local focusLostConn = portBox.FocusLost:Connect(function()
		portFocused = false
		portStroke.Color = lineDividerColor
		commitPortInput()
	end)

	track(unpinBtn.MouseEnter:Connect(function()
		hoveringUnpin = true
		unpinBtn.BackgroundColor3 = btnHoverColor
	end))

	track(unpinBtn.MouseLeave:Connect(function()
		hoveringUnpin = false
		unpinBtn.BackgroundColor3 = btnBgColor
	end))

	onClick(unpinBtn, function()
		callbacks.onUnpinPort()
	end)

	track(reconnectBtn.MouseEnter:Connect(function()
		hoveringReconnect = true
		reconnectBtn.BackgroundColor3 = btnHoverColor
	end))

	track(reconnectBtn.MouseLeave:Connect(function()
		hoveringReconnect = false
		reconnectBtn.BackgroundColor3 = btnBgColor
	end))

	onClick(reconnectBtn, function()
		if portFocused then
			portFocused = false
			portStroke.Color = lineDividerColor
			if portBox:IsFocused() then
				portBox:ReleaseFocus(false)
			end
		end
		if not commitPortInput() then
			callbacks.onReconnect()
		end
	end)

	track(clearBtn.MouseEnter:Connect(function()
		clearBtn.TextColor3 = mainTextColor
	end))

	track(clearBtn.MouseLeave:Connect(function()
		clearBtn.TextColor3 = mutedTextColor
	end))

	onClick(clearBtn, function()
		callbacks.onClearActivity()
	end)

	type ActivityRow = {
		frame: Frame,
		iconLabel: TextLabel,
		timeLabel: TextLabel,
		msgLabel: TextLabel,
	}
	local activityRows: { ActivityRow } = {}

	type HistoryRow = {
		frame: Frame,
		headerBtn: TextButton,
		pathsLabel: TextLabel,
		key: string,
	}
	local historyRows: { HistoryRow } = {}

	type ErrorRow = {
		btn: TextButton,
		msgLabel: TextLabel,
		hintLabel: TextLabel,
		path: string?,
	}
	local errorRows: { ErrorRow } = {}

	local render: (vm: ViewModel) -> ()

	track(pauseBtn.MouseEnter:Connect(function()
		hoveringPause = true
		pauseBtn.BackgroundColor3 = btnHoverColor
	end))
	track(pauseBtn.MouseLeave:Connect(function()
		hoveringPause = false
		pauseBtn.BackgroundColor3 = btnBgColor
	end))
	onClick(pauseBtn, function()
		callbacks.onTogglePause()
	end)

	track(disableBtn.MouseEnter:Connect(function()
		hoveringDisable = true
		disableBtn.BackgroundColor3 = btnHoverColor
	end))
	track(disableBtn.MouseLeave:Connect(function()
		hoveringDisable = false
		disableBtn.BackgroundColor3 = btnBgColor
	end))
	onClick(disableBtn, function()
		if lastVm and lastVm.state == "disabled" then
			confirmingDisable = false
			callbacks.onSetSyncDisabled(false)
		else
			confirmingDisable = not confirmingDisable
			if lastVm then
				render(lastVm)
			end
		end
	end)

	onClick(confirmDisableBtn, function()
		confirmingDisable = false
		callbacks.onSetSyncDisabled(true)
	end)

	onClick(cancelDisableBtn, function()
		confirmingDisable = false
		if lastVm then
			render(lastVm)
		end
	end)

	onClick(tabActivityBtn, function()
		activeTab = "activity"
		updateTabsVisual()
	end)
	onClick(tabHistoryBtn, function()
		activeTab = "history"
		updateTabsVisual()
	end)
	onClick(tabErrorsBtn, function()
		activeTab = "errors"
		updateTabsVisual()
	end)

	render = function(vm: ViewModel)
		lastVm = vm
		currentPort = vm.port
		currentPinned = vm.portPinned
		versionBadge.Text = "v" .. vm.version

		local pal = statusPalette()
		local hasErrors = #vm.errorItems > 0
		local meta = pal[vm.state] or pal["connecting"]
		local showErr = hasErrors and (vm.state == "connected" or vm.state == "busy")
		local accent = if showErr then pal["refused"].color else meta.color
		local statusLabel = if showErr then "Sync Error" else meta.label

		statusDot.BackgroundColor3 = accent
		if vm.state == "connected" or vm.state == "busy" or vm.state == "paused" then
			projectTitle.Text = if vm.project ~= "" then vm.project else "Connected"
		elseif vm.state == "disabled" then
			projectTitle.Text = "Sync Disabled"
		elseif vm.state == "refused" then
			projectTitle.Text = "Refused"
		else
			projectTitle.Text = "Umbilical"
		end

		if showErr then
			statusValue.Text = if vm.revision > 0 then `{statusLabel} · r{vm.revision}` else statusLabel
		elseif vm.state == "paused" then
			statusValue.Text = if vm.pendingRevisions > 0
				then `Paused ({vm.pendingRevisions} pending)`
				else "Paused"
		elseif vm.state == "connected" and vm.revision > 0 then
			statusValue.Text = `{statusLabel} · r{vm.revision}`
		elseif vm.state == "connecting" then
			statusValue.Text = `{statusLabel} · :{vm.port}`
		elseif vm.state == "busy" and vm.detail ~= "" then
			statusValue.Text = vm.detail
		else
			statusValue.Text = statusLabel
		end
		statusValue.TextColor3 = accent

		if vm.instances > 0 then
			telemetryValue.Text = `{vm.instances} inst · {vm.logsCount} logs`
		elseif vm.logsCount > 0 then
			telemetryValue.Text = `{vm.logsCount} logs streamed`
		elseif vm.placeId ~= 0 then
			telemetryValue.Text = `PlaceId {vm.placeId} (published)`
		else
			telemetryValue.Text = "Waiting for sync"
		end

		if vm.lastSyncTime and vm.lastSyncLatencyMs then
			local ms = math.max(0, math.floor(vm.lastSyncLatencyMs + 0.5))
			lastSyncValue.Text = `{vm.lastSyncTime} ({ms} ms)`
		elseif vm.lastSyncTime then
			lastSyncValue.Text = vm.lastSyncTime
		else
			lastSyncValue.Text = "—"
		end

		-- Diagnostics callout with actionable next steps
		local diagMessage: string? = nil
		local diagColor = pal["refused"].color
		if vm.state == "disabled" then
			confirmingDisable = false
			if vm.placeId ~= 0 and string.sub(vm.detail, 1, 9) == "Published" then
				diagMessage =
					`Published place (PlaceId {vm.placeId}). Click Enable Sync to sync your files into it for this session; files win over edits made in Studio.`
			else
				diagMessage = "Sync disabled for this place. Click Enable Sync below to resume."
			end
			diagColor = pal["connecting"].color
		elseif vm.state == "paused" then
			diagMessage = if vm.pendingRevisions > 0
				then `Sync paused — {vm.pendingRevisions} pending revision(s) not applied. Click Resume for a full sync.`
				else "Sync paused for this session. Incoming patches are held until you click Resume."
			diagColor = pal["paused"].color
		elseif vm.state == "refused" then
			diagMessage = `Refused: {vm.detail}. Check servePlaceIds/blockedPlaceIds or switch port.`
			diagColor = pal["refused"].color
		elseif vm.serverError then
			diagMessage = `Project error: {vm.serverError}. Fix the project file and save to resume.`
			diagColor = pal["refused"].color
		elseif #vm.lastErrors > 0 then
			diagMessage = `{#vm.lastErrors} apply error(s): {vm.lastErrors[1]}`
			diagColor = pal["refused"].color
		elseif vm.state == "connecting" and vm.detail ~= "" and string.sub(vm.detail, 1, 5) ~= "ws://" then
			diagMessage =
				`Cannot reach 127.0.0.1:{vm.port} ({vm.detail}). Start 'umbilical serve' or enter another port.`
			diagColor = pal["connecting"].color
		end

		if diagMessage then
			banner.Visible = true
			bannerDivider.Visible = true
			bannerText.Text = diagMessage
			bannerText.TextColor3 = mainTextColor
			bannerAccent.BackgroundColor3 = diagColor
			banner.BackgroundColor3 = diagColor:Lerp(bgColor, if dark then 0.86 else 0.90)
		else
			banner.Visible = false
			bannerDivider.Visible = false
		end

		if not portFocused then
			portBox.Text = tostring(vm.port)
		end
		portBox.TextEditable = not vm.portPinned
		portBox.TextColor3 = if vm.portPinned then mutedTextColor else mainTextColor
		pinnedLabel.Visible = vm.portPinned
		unpinBtn.Visible = vm.portPinned
		pinHintRow.Visible = vm.portPinned
		reconnectBtn.Visible = vm.state ~= "disabled"

		pauseBtn.Visible = vm.state ~= "disabled"
		pauseBtn.Text = if vm.paused then "Resume" else "Pause"
		disableBtn.Visible = true
		disableBtn.Text = if vm.state == "disabled" then "Enable Sync" else "Disable Sync"
		actionsRow.Visible = pauseBtn.Visible or disableBtn.Visible
		disableConfirmRow.Visible = confirmingDisable and vm.state ~= "disabled"

		-- Activity rows (newest first, fixed time + level icon + wrapped message)
		local needed = #vm.activity
		activityEmpty.Visible = needed == 0
		if needed == 0 then
			activityEmpty.Text = if vm.state == "connecting"
				then `No activity yet — waiting for umbilical serve on :{vm.port}.`
				elseif vm.state == "disabled" then "Sync is disabled for this place."
				else "No activity yet."
		end
		for i = 1, needed do
			local row = activityRows[i]
			if not row then
				local frame = Instance.new("Frame")
				frame.Size = UDim2.new(1, 0, 0, 0)
				frame.AutomaticSize = Enum.AutomaticSize.Y
				frame.BackgroundTransparency = 1
				frame.ClipsDescendants = true
				frame.Parent = activityList

				local rl = Instance.new("UIListLayout")
				rl.FillDirection = Enum.FillDirection.Horizontal
				rl.VerticalAlignment = Enum.VerticalAlignment.Top
				rl.Padding = UDim.new(0, 5)
				rl.SortOrder = Enum.SortOrder.LayoutOrder
				rl.Parent = frame

				local tLbl = Instance.new("TextLabel")
				tLbl.LayoutOrder = 1
				tLbl.Size = UDim2.new(0, 50, 0, 16)
				tLbl.BackgroundTransparency = 1
				tLbl.FontFace = FONT_MONO
				tLbl.TextSize = 11
				tLbl.TextXAlignment = Enum.TextXAlignment.Left
				tLbl.Parent = frame
				flex(tLbl, Enum.UIFlexMode.None)

				local iLbl = Instance.new("TextLabel")
				iLbl.LayoutOrder = 2
				iLbl.Size = UDim2.new(0, 12, 0, 16)
				iLbl.BackgroundTransparency = 1
				iLbl.FontFace = FONT_BOLD
				iLbl.TextSize = 11
				iLbl.TextXAlignment = Enum.TextXAlignment.Center
				iLbl.Parent = frame
				flex(iLbl, Enum.UIFlexMode.None)

				local mLbl = Instance.new("TextLabel")
				mLbl.LayoutOrder = 3
				mLbl.Size = UDim2.new(0, 0, 0, 0)
				mLbl.AutomaticSize = Enum.AutomaticSize.Y
				mLbl.BackgroundTransparency = 1
				mLbl.FontFace = FONT_REGULAR
				mLbl.TextSize = 12
				mLbl.TextWrapped = true
				mLbl.TextXAlignment = Enum.TextXAlignment.Left
				mLbl.TextYAlignment = Enum.TextYAlignment.Top
				mLbl.Parent = frame
				flex(mLbl, Enum.UIFlexMode.Fill)

				row = { frame = frame, iconLabel = iLbl, timeLabel = tLbl, msgLabel = mLbl }
				activityRows[i] = row
			end
			local entry = vm.activity[needed - i + 1]
			row.frame.LayoutOrder = i
			row.frame.Visible = true
			row.timeLabel.Text = entry.time
			row.timeLabel.TextColor3 = mutedTextColor
			row.msgLabel.Text = entry.text
			if entry.level == "error" then
				row.iconLabel.Text = "✕"
				row.iconLabel.TextColor3 = pal["refused"].color
				row.msgLabel.TextColor3 = pal["refused"].color
			elseif entry.level == "warn" then
				row.iconLabel.Text = "!"
				row.iconLabel.TextColor3 = pal["connecting"].color
				row.msgLabel.TextColor3 = pal["connecting"].color
			elseif entry.level == "ok" then
				row.iconLabel.Text = "✓"
				row.iconLabel.TextColor3 = pal["connected"].color
				row.msgLabel.TextColor3 = pal["connected"].color
			else
				row.iconLabel.Text = "•"
				row.iconLabel.TextColor3 = pal["busy"].color
				row.msgLabel.TextColor3 = mainTextColor
			end
		end
		for i = needed + 1, #activityRows do
			activityRows[i].frame.Visible = false
		end

		-- History rows (newest first, expandable to reveal touched instance paths)
		local histCount = #vm.history
		historyEmpty.Visible = histCount == 0
		for i = 1, histCount do
			local row = historyRows[i]
			if not row then
				local frame = Instance.new("Frame")
				frame.Name = "HistoryRow"
				frame.Size = UDim2.new(1, 0, 0, 0)
				frame.AutomaticSize = Enum.AutomaticSize.Y
				frame.BackgroundTransparency = 1
				frame.Parent = historyList

				local hl = Instance.new("UIListLayout")
				hl.FillDirection = Enum.FillDirection.Vertical
				hl.Padding = UDim.new(0, 2)
				hl.SortOrder = Enum.SortOrder.LayoutOrder
				hl.Parent = frame

				local headerBtn = Instance.new("TextButton")
				headerBtn.Name = "HistoryHeader"
				headerBtn.LayoutOrder = 1
				headerBtn.Size = UDim2.new(1, 0, 0, 0)
				headerBtn.AutomaticSize = Enum.AutomaticSize.Y
				headerBtn.BackgroundTransparency = 1
				headerBtn.BorderSizePixel = 0
				headerBtn.FontFace = FONT_MONO
				headerBtn.TextSize = 11
				headerBtn.TextWrapped = true
				headerBtn.TextXAlignment = Enum.TextXAlignment.Left
				headerBtn.Parent = frame

				local pathsLabel = Instance.new("TextLabel")
				pathsLabel.Name = "HistoryPaths"
				pathsLabel.LayoutOrder = 2
				pathsLabel.Size = UDim2.new(1, 0, 0, 0)
				pathsLabel.AutomaticSize = Enum.AutomaticSize.Y
				pathsLabel.BackgroundTransparency = 1
				pathsLabel.FontFace = FONT_MONO
				pathsLabel.TextSize = 11
				pathsLabel.TextWrapped = true
				pathsLabel.TextXAlignment = Enum.TextXAlignment.Left
				pathsLabel.Visible = false
				pathsLabel.Parent = frame
				padding(pathsLabel, 0, 4, 4, 14)

				local newRow: HistoryRow = {
					frame = frame,
					headerBtn = headerBtn,
					pathsLabel = pathsLabel,
					key = "",
				}
				onClick(headerBtn, function()
					if newRow.key ~= "" then
						expandedHistory[newRow.key] = not expandedHistory[newRow.key]
						if lastVm then
							render(lastVm)
						end
					end
				end)
				row = newRow
				historyRows[i] = newRow
			end
			local entry = vm.history[histCount - i + 1]
			local key = `{entry.revision}:{entry.time}:{i}`
			row.key = key
			row.frame.LayoutOrder = i
			row.frame.Visible = true
			local expanded = expandedHistory[key] == true
			local chevron = if expanded then "▾" else "▸"
			local ms = math.max(0, math.floor(entry.latencyMs + 0.5))
			row.headerBtn.Text =
				`{chevron} r{entry.revision} · {entry.time} · +{entry.added} ~{entry.updated} -{entry.removed} · {ms} ms`
			row.headerBtn.TextColor3 = if entry.errors > 0 then pal["refused"].color else mainTextColor
			row.pathsLabel.Visible = expanded
			row.pathsLabel.TextColor3 = mutedTextColor
			if expanded then
				row.pathsLabel.Text = if #entry.paths > 0
					then table.concat(entry.paths, "\n")
					else "(no instance paths recorded)"
			end
		end
		for i = histCount + 1, #historyRows do
			historyRows[i].frame.Visible = false
		end

		-- Error details rows (clickable to select the instance in Explorer)
		local errCount = #vm.errorItems
		errorsEmpty.Visible = errCount == 0
		for i = 1, errCount do
			local row = errorRows[i]
			if not row then
				local btn = Instance.new("TextButton")
				btn.Name = "ErrorRow"
				btn.Size = UDim2.new(1, 0, 0, 0)
				btn.AutomaticSize = Enum.AutomaticSize.Y
				btn.BorderSizePixel = 0
				btn.AutoButtonColor = false
				btn.Text = ""
				btn.Parent = errorsList
				corner(btn, 4)
				padding(btn, 4, 6, 4, 6)

				local el = Instance.new("UIListLayout")
				el.FillDirection = Enum.FillDirection.Vertical
				el.Padding = UDim.new(0, 2)
				el.SortOrder = Enum.SortOrder.LayoutOrder
				el.Parent = btn

				local msgLbl = Instance.new("TextLabel")
				msgLbl.Name = "ErrorMsg"
				msgLbl.LayoutOrder = 1
				msgLbl.Size = UDim2.new(1, 0, 0, 0)
				msgLbl.AutomaticSize = Enum.AutomaticSize.Y
				msgLbl.BackgroundTransparency = 1
				msgLbl.FontFace = FONT_REGULAR
				msgLbl.TextSize = 12
				msgLbl.TextWrapped = true
				msgLbl.TextXAlignment = Enum.TextXAlignment.Left
				msgLbl.Parent = btn

				local hintLbl = Instance.new("TextLabel")
				hintLbl.Name = "ErrorHint"
				hintLbl.LayoutOrder = 2
				hintLbl.Size = UDim2.new(1, 0, 0, 0)
				hintLbl.AutomaticSize = Enum.AutomaticSize.Y
				hintLbl.BackgroundTransparency = 1
				hintLbl.FontFace = FONT_MONO
				hintLbl.TextSize = 10
				hintLbl.TextWrapped = true
				hintLbl.TextXAlignment = Enum.TextXAlignment.Left
				hintLbl.Parent = btn

				local newErrRow: ErrorRow = {
					btn = btn,
					msgLabel = msgLbl,
					hintLabel = hintLbl,
					path = nil,
				}
				onClick(btn, function()
					if newErrRow.path then
						callbacks.onSelectInstance(newErrRow.path)
					end
				end)
				row = newErrRow
				errorRows[i] = newErrRow
			end
			local item = vm.errorItems[i]
			row.path = item.path
			row.btn.LayoutOrder = i
			row.btn.Visible = true
			local itemColor = if item.kind == "rebuild" then pal["connecting"].color else pal["refused"].color
			row.btn.BackgroundColor3 = itemColor:Lerp(bgColor, if dark then 0.88 else 0.92)
			row.msgLabel.Text = item.message
			row.msgLabel.TextColor3 = mainTextColor
			if item.path then
				row.hintLabel.Visible = true
				row.hintLabel.Text = `Select in Explorer: {item.path}`
				row.hintLabel.TextColor3 = itemColor
			else
				row.hintLabel.Visible = false
			end
		end
		for i = errCount + 1, #errorRows do
			errorRows[i].btn.Visible = false
		end

		updateTabsVisual()
		updateResponsiveLayout()
		button:SetActive(widget.Enabled)
	end

	return {
		render = render,
		setOpen = function(open: boolean)
			widget.Enabled = open
			button:SetActive(open)
			if open then
				updateResponsiveLayout()
			end
		end,
		destroy = function()
			themeConn:Disconnect()
			sizeConn:Disconnect()
			rootSizeConn:Disconnect()
			clickConn:Disconnect()
			enabledConn:Disconnect()
			focusGainedConn:Disconnect()
			focusLostConn:Disconnect()
			for _, conn in allConnections do
				conn:Disconnect()
			end
			table.clear(allConnections)
		end,
	}
end

return UI
