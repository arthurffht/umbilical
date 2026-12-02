--!strict
-- Native Roblox Studio (Next-Gen Foundation) DockWidget UI and theme-aware toolbar button for Umbilical.
-- Uses BuilderSans typography, flat surface hierarchy separated by 1px hairline dividers, Properties-style
-- key-value rows, and responsive layout switching across Narrow Sidebar, Floating, and Wide Bottom Dock sizes
-- via UIListLayout + UIFlexItem + AutomaticSize + ScrollingFrame.

local UI = {}

export type State = "disabled" | "connecting" | "connected" | "busy" | "refused"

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
	serverError: string?,
	lastErrors: { string },
	activity: { { time: string, level: string, text: string } },
}

export type Callbacks = {
	onPortChanged: (port: number) -> (),
	onUnpinPort: () -> (),
	onInvalidPort: (raw: string) -> (),
	onReconnect: () -> (),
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
	connecting = { label = "Waiting", color = Color3.fromRGB(251, 191, 36) },
	refused = { label = "Refused", color = Color3.fromRGB(248, 113, 113) },
	disabled = { label = "Off", color = Color3.fromRGB(148, 163, 184) },
}

local STATUS_LIGHT: { [string]: { label: string, color: Color3 } } = {
	connected = { label = "In Sync", color = Color3.fromRGB(16, 138, 86) },
	busy = { label = "Running", color = Color3.fromRGB(37, 99, 235) },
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
	versionBadge.Text = "0.3.0"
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

	local paneDivider = divider(body, 2, false)
	paneDivider.Name = "PaneDivider"

	-- 2B. Activity Pane (fills remaining space cleanly in both Vertical and Horizontal modes) ---------------------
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
	activityHeader.Size = UDim2.new(1, 0, 0, 24)
	activityHeader.BorderSizePixel = 0
	activityHeader.Parent = activityPane
	padding(activityHeader, 0, 12, 0, 12)
	flex(activityHeader, Enum.UIFlexMode.None)

	local activityTitle = Instance.new("TextLabel")
	activityTitle.Size = UDim2.new(1, -80, 1, 0)
	activityTitle.BackgroundTransparency = 1
	activityTitle.FontFace = FONT_BOLD
	activityTitle.TextSize = 11
	activityTitle.TextXAlignment = Enum.TextXAlignment.Left
	activityTitle.Text = "ACTIVITY"
	activityTitle.Parent = activityHeader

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
	activityRightLayout.Padding = UDim.new(0, 8)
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

	local activityCount = Instance.new("TextLabel")
	activityCount.LayoutOrder = 2
	activityCount.AutomaticSize = Enum.AutomaticSize.X
	activityCount.Size = UDim2.new(0, 0, 1, 0)
	activityCount.BackgroundTransparency = 1
	activityCount.FontFace = FONT_MONO
	activityCount.TextSize = 11
	activityCount.TextXAlignment = Enum.TextXAlignment.Right
	activityCount.Text = "0"
	activityCount.Parent = activityRight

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

	local activityListLayout = Instance.new("UIListLayout")
	activityListLayout.FillDirection = Enum.FillDirection.Vertical
	activityListLayout.Padding = UDim.new(0, 3)
	activityListLayout.SortOrder = Enum.SortOrder.LayoutOrder
	activityListLayout.Parent = activityScroll

	local activityEmpty = Instance.new("TextLabel")
	activityEmpty.Name = "ActivityEmpty"
	activityEmpty.LayoutOrder = 0
	activityEmpty.Size = UDim2.new(1, 0, 0, 0)
	activityEmpty.AutomaticSize = Enum.AutomaticSize.Y
	activityEmpty.BackgroundTransparency = 1
	activityEmpty.FontFace = FONT_REGULAR
	activityEmpty.TextSize = 12
	activityEmpty.TextWrapped = true
	activityEmpty.TextXAlignment = Enum.TextXAlignment.Left
	activityEmpty.Text = "No activity yet — waiting for sync events."
	activityEmpty.Parent = activityScroll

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
	local portFocused = false
	local portInvalid = false
	local currentPort = 34873
	local currentPinned = false

	local allKeyLabels = { statusKey, portKey, telemetryKey, lastSyncKey }

	local function statusPalette(): { [string]: { label: string, color: Color3 } }
		return if dark then STATUS_DARK else STATUS_LIGHT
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
		activityTitle.TextColor3 = mutedTextColor
		activityCount.TextColor3 = mutedTextColor
		clearBtn.TextColor3 = mutedTextColor
		telemetryValue.TextColor3 = mainTextColor
		lastSyncValue.TextColor3 = mainTextColor
		hostPrefix.TextColor3 = mutedTextColor
		pinnedLabel.TextColor3 = mutedTextColor
		activityEmpty.TextColor3 = mutedTextColor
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
		unpinBtn.BackgroundColor3 = if hoveringUnpin then btnHoverColor else btnBgColor
		unpinBtn.TextColor3 = mainTextColor
		unpinStroke.Color = lineDividerColor

		reconnectBtn.BackgroundColor3 = if hoveringReconnect then btnHoverColor else btnBgColor
		reconnectBtn.TextColor3 = mainTextColor
		reconnectStroke.Color = lineDividerColor

		activityScroll.ScrollBarImageColor3 = mutedTextColor
		inspectorPane.ScrollBarImageColor3 = mutedTextColor
	end

	-- Responsive layout adaptation across Narrow Sidebar, Floating, and Wide Bottom Dock --------------------------
	local function updateResponsiveLayout()
		local size = if root.AbsoluteSize.X > 0 and root.AbsoluteSize.Y > 0
			then root.AbsoluteSize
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
			local maxInspectorH = math.max(114, math.floor((h - 41) * 0.62))
			local remaining = h - 41 - math.min(inspectorPane.AbsoluteSize.Y, maxInspectorH)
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
	end

	applyTheme()
	updateResponsiveLayout()

	local themeConn = settings().Studio.ThemeChanged:Connect(applyTheme)
	local sizeConn = widget:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateResponsiveLayout)
	local rootSizeConn = root:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateResponsiveLayout)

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

	local unpinHoverInConn = unpinBtn.MouseEnter:Connect(function()
		hoveringUnpin = true
		unpinBtn.BackgroundColor3 = btnHoverColor
	end)

	local unpinHoverOutConn = unpinBtn.MouseLeave:Connect(function()
		hoveringUnpin = false
		unpinBtn.BackgroundColor3 = btnBgColor
	end)

	local unpinConn = unpinBtn.MouseButton1Click:Connect(function()
		callbacks.onUnpinPort()
	end)

	local hoverInConn = reconnectBtn.MouseEnter:Connect(function()
		hoveringReconnect = true
		reconnectBtn.BackgroundColor3 = btnHoverColor
	end)

	local hoverOutConn = reconnectBtn.MouseLeave:Connect(function()
		hoveringReconnect = false
		reconnectBtn.BackgroundColor3 = btnBgColor
	end)

	local reconnectConn = reconnectBtn.MouseButton1Click:Connect(function()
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

	local clearHoverInConn = clearBtn.MouseEnter:Connect(function()
		clearBtn.TextColor3 = mainTextColor
	end)

	local clearHoverOutConn = clearBtn.MouseLeave:Connect(function()
		clearBtn.TextColor3 = mutedTextColor
	end)

	local clearConn = clearBtn.MouseButton1Click:Connect(function()
		callbacks.onClearActivity()
	end)

	type ActivityRow = {
		frame: Frame,
		iconLabel: TextLabel,
		timeLabel: TextLabel,
		msgLabel: TextLabel,
	}
	local activityRows: { ActivityRow } = {}

	local function render(vm: ViewModel)
		currentPort = vm.port
		currentPinned = vm.portPinned
		versionBadge.Text = "v" .. vm.version

		local pal = statusPalette()
		local hasErrors = vm.serverError ~= nil or #vm.lastErrors > 0
		local meta = pal[vm.state] or pal["connecting"]
		local showErr = hasErrors and (vm.state == "connected" or vm.state == "busy")
		local accent = if showErr then pal["refused"].color else meta.color
		local statusLabel = if showErr then "Sync Error" else meta.label

		statusDot.BackgroundColor3 = accent
		if vm.state == "connected" or vm.state == "busy" then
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
			telemetryValue.Text = `PlaceId {vm.placeId} (local only)`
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
			if vm.placeId ~= 0 then
				diagMessage = `Published place (PlaceId {vm.placeId}). Open a local .rbxl file to sync.`
			else
				diagMessage =
					"Sync disabled by Workspace.UmbilicalDisableSync. Clear the attribute to re-enable."
			end
			diagColor = pal["connecting"].color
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

		-- Activity rows (newest first, fixed time + level icon + wrapped message)
		local needed = #vm.activity
		activityCount.Text = tostring(needed)
		clearBtn.Visible = needed > 0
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
				frame.Parent = activityScroll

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
			unpinHoverInConn:Disconnect()
			unpinHoverOutConn:Disconnect()
			unpinConn:Disconnect()
			hoverInConn:Disconnect()
			hoverOutConn:Disconnect()
			reconnectConn:Disconnect()
			clearHoverInConn:Disconnect()
			clearHoverOutConn:Disconnect()
			clearConn:Disconnect()
		end,
	}
end

return UI
