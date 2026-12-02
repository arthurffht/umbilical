--!strict
-- Compact, theme-aware DockWidget UI and toolbar button for the Umbilical Studio plugin.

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
	port: number,
	portPinned: boolean,
	placeId: number,
	serverError: string?,
	lastErrors: { string },
	activity: { { time: string, level: string, text: string } },
}

export type Callbacks = {
	onPortChanged: (port: number) -> (),
	onReconnect: () -> (),
}

export type Handle = {
	render: (vm: ViewModel) -> (),
	setOpen: (open: boolean) -> (),
	destroy: () -> (),
}

local ICON_URI = "rbxasset://textures/Umbilical/icon.png"

local STATUS_META: { [string]: { label: string, color: Color3 } } = {
	connected = { label = "In Sync", color = Color3.fromRGB(30, 215, 148) },
	busy = { label = "Running", color = Color3.fromRGB(56, 189, 248) },
	connecting = { label = "Waiting", color = Color3.fromRGB(245, 176, 65) },
	refused = { label = "Refused", color = Color3.fromRGB(239, 83, 80) },
	disabled = { label = "Off", color = Color3.fromRGB(148, 163, 184) },
}

local ERROR_COLOR = Color3.fromRGB(239, 83, 80)
local WARN_COLOR = Color3.fromRGB(245, 176, 65)
local OK_COLOR = Color3.fromRGB(30, 215, 148)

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

local function padding(parent: Instance, top: number, right: number, bottom: number, left: number)
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, top)
	p.PaddingRight = UDim.new(0, right)
	p.PaddingBottom = UDim.new(0, bottom)
	p.PaddingLeft = UDim.new(0, left)
	p.Parent = parent
end

local function flexFill(parent: Instance)
	local f = Instance.new("UIFlexItem")
	f.FlexMode = Enum.UIFlexMode.Fill
	f.Parent = parent
end

local function createMetricCell(
	parent: Instance,
	labelText: string,
	order: number
): (Frame, UIStroke, TextLabel, TextLabel)
	local cell = Instance.new("Frame")
	cell.Name = labelText
	cell.LayoutOrder = order
	cell.Size = UDim2.new(0, 0, 1, 0)
	cell.BorderSizePixel = 0
	cell.Parent = parent
	flexFill(cell)
	corner(cell, 6)
	padding(cell, 5, 8, 5, 8)
	local cellStroke = stroke(cell, 1)

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 0, 12)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamMedium
	label.TextSize = 10
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Text = string.upper(labelText)
	label.Parent = cell

	local value = Instance.new("TextLabel")
	value.Size = UDim2.new(1, 0, 0, 18)
	value.Position = UDim2.fromOffset(0, 14)
	value.BackgroundTransparency = 1
	value.Font = Enum.Font.RobotoMono
	value.TextSize = 14
	value.TextXAlignment = Enum.TextXAlignment.Left
	value.TextTruncate = Enum.TextTruncate.AtEnd
	value.Text = "-"
	value.Parent = cell

	return cell, cellStroke, label, value
end

function UI.create(pluginObject: Plugin, callbacks: Callbacks): Handle
	local toolbar = pluginObject:CreateToolbar("Umbilical")
	local button =
		toolbar:CreateButton("Umbilical", "Open Umbilical sync status and telemetry", ICON_URI, "Umbilical")
	button.ClickableWhenViewportHidden = true

	local widget = pluginObject:CreateDockWidgetPluginGuiAsync(
		"UmbilicalStatusV2",
		DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 348, 348, 286, 280)
	)
	widget.Title = "Umbilical"
	widget.Name = "Umbilical"

	-- Root background
	local root = Instance.new("Frame")
	root.Name = "Root"
	root.Size = UDim2.fromScale(1, 1)
	root.BorderSizePixel = 0
	root.ClipsDescendants = true
	root.Parent = widget
	padding(root, 12, 12, 12, 12)

	local rootLayout = Instance.new("UIListLayout")
	rootLayout.FillDirection = Enum.FillDirection.Vertical
	rootLayout.Padding = UDim.new(0, 8)
	rootLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rootLayout.Parent = root

	-- 1. Header ---------------------------------------------------------------------------------------------------
	local header = Instance.new("Frame")
	header.Name = "Header"
	header.LayoutOrder = 1
	header.Size = UDim2.new(1, 0, 0, 28)
	header.BackgroundTransparency = 1
	header.Parent = root

	local brand = Instance.new("Frame")
	brand.Size = UDim2.new(1, -110, 1, 0)
	brand.BackgroundTransparency = 1
	brand.Parent = header

	local brandLayout = Instance.new("UIListLayout")
	brandLayout.FillDirection = Enum.FillDirection.Horizontal
	brandLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	brandLayout.Padding = UDim.new(0, 8)
	brandLayout.SortOrder = Enum.SortOrder.LayoutOrder
	brandLayout.Parent = brand

	-- Icon tile with crisp vector fallback hidden once the PNG asset loads
	local iconTile = Instance.new("Frame")
	iconTile.Name = "Icon"
	iconTile.LayoutOrder = 1
	iconTile.Size = UDim2.fromOffset(26, 26)
	iconTile.BackgroundColor3 = Color3.fromRGB(16, 22, 31)
	iconTile.BackgroundTransparency = 1
	iconTile.BorderSizePixel = 0
	iconTile.Parent = brand
	corner(iconTile, 7)

	local iconGlyph = Instance.new("TextLabel")
	iconGlyph.Size = UDim2.fromScale(1, 1)
	iconGlyph.BackgroundColor3 = Color3.fromRGB(16, 22, 31)
	iconGlyph.BackgroundTransparency = 0
	iconGlyph.Font = Enum.Font.GothamBold
	iconGlyph.TextSize = 14
	iconGlyph.TextColor3 = Color3.fromRGB(30, 238, 186)
	iconGlyph.Text = "U"
	iconGlyph.ZIndex = 1
	iconGlyph.Parent = iconTile
	corner(iconGlyph, 7)

	local iconImage = Instance.new("ImageLabel")
	iconImage.Size = UDim2.fromScale(1, 1)
	iconImage.BackgroundTransparency = 1
	iconImage.Image = ICON_URI
	iconImage.ScaleType = Enum.ScaleType.Fit
	iconImage.ZIndex = 2
	iconImage.Parent = iconTile

	local function syncIconFallback()
		iconGlyph.Visible = not iconImage.IsLoaded
	end
	syncIconFallback()
	local iconLoadedConn = iconImage:GetPropertyChangedSignal("IsLoaded"):Connect(syncIconFallback)

	local titleLabel = Instance.new("TextLabel")
	titleLabel.LayoutOrder = 2
	titleLabel.AutomaticSize = Enum.AutomaticSize.X
	titleLabel.Size = UDim2.new(0, 0, 1, 0)
	titleLabel.BackgroundTransparency = 1
	titleLabel.Font = Enum.Font.GothamBold
	titleLabel.TextSize = 15
	titleLabel.Text = "Umbilical"
	titleLabel.Parent = brand

	local versionLabel = Instance.new("TextLabel")
	versionLabel.LayoutOrder = 3
	versionLabel.AutomaticSize = Enum.AutomaticSize.X
	versionLabel.Size = UDim2.new(0, 0, 1, 0)
	versionLabel.BackgroundTransparency = 1
	versionLabel.Font = Enum.Font.RobotoMono
	versionLabel.TextSize = 11
	versionLabel.Text = "v0.2.0"
	versionLabel.Parent = brand

	-- Status pill (top-right)
	local pill = Instance.new("Frame")
	pill.Name = "StatusPill"
	pill.AnchorPoint = Vector2.new(1, 0.5)
	pill.Position = UDim2.new(1, 0, 0.5, 0)
	pill.AutomaticSize = Enum.AutomaticSize.X
	pill.Size = UDim2.fromOffset(0, 22)
	pill.BorderSizePixel = 0
	pill.Parent = header
	corner(pill, 11)
	padding(pill, 0, 9, 0, 8)
	local pillStroke = stroke(pill, 1)

	local pillLayout = Instance.new("UIListLayout")
	pillLayout.FillDirection = Enum.FillDirection.Horizontal
	pillLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	pillLayout.Padding = UDim.new(0, 6)
	pillLayout.SortOrder = Enum.SortOrder.LayoutOrder
	pillLayout.Parent = pill

	local statusDot = Instance.new("Frame")
	statusDot.LayoutOrder = 1
	statusDot.Size = UDim2.fromOffset(7, 7)
	statusDot.BorderSizePixel = 0
	statusDot.Parent = pill
	corner(statusDot, 4)

	local statusText = Instance.new("TextLabel")
	statusText.LayoutOrder = 2
	statusText.AutomaticSize = Enum.AutomaticSize.X
	statusText.Size = UDim2.new(0, 0, 1, 0)
	statusText.BackgroundTransparency = 1
	statusText.Font = Enum.Font.GothamMedium
	statusText.TextSize = 11
	statusText.Text = "Waiting"
	statusText.Parent = pill

	-- 2. Summary card ---------------------------------------------------------------------------------------------
	local card = Instance.new("Frame")
	card.Name = "SummaryCard"
	card.LayoutOrder = 2
	card.Size = UDim2.new(1, 0, 0, 96)
	card.BorderSizePixel = 0
	card.Parent = root
	corner(card, 8)
	padding(card, 10, 10, 9, 10)
	local cardStroke = stroke(card, 1)

	local cardTop = Instance.new("Frame")
	cardTop.Size = UDim2.new(1, 0, 0, 18)
	cardTop.BackgroundTransparency = 1
	cardTop.Parent = card

	local projectLabel = Instance.new("TextLabel")
	projectLabel.Size = UDim2.new(1, -76, 1, 0)
	projectLabel.BackgroundTransparency = 1
	projectLabel.Font = Enum.Font.GothamBold
	projectLabel.TextSize = 13
	projectLabel.TextXAlignment = Enum.TextXAlignment.Left
	projectLabel.TextTruncate = Enum.TextTruncate.AtEnd
	projectLabel.Text = "Waiting for server"
	projectLabel.Parent = cardTop

	local placeBadge = Instance.new("TextLabel")
	placeBadge.AnchorPoint = Vector2.new(1, 0.5)
	placeBadge.Position = UDim2.new(1, 0, 0.5, 0)
	placeBadge.AutomaticSize = Enum.AutomaticSize.X
	placeBadge.Size = UDim2.fromOffset(0, 16)
	placeBadge.BackgroundTransparency = 1
	placeBadge.Font = Enum.Font.RobotoMono
	placeBadge.TextSize = 10
	placeBadge.Text = "LOCAL"
	placeBadge.Parent = cardTop

	local metricsRow = Instance.new("Frame")
	metricsRow.Size = UDim2.new(1, 0, 0, 40)
	metricsRow.Position = UDim2.fromOffset(0, 23)
	metricsRow.BackgroundTransparency = 1
	metricsRow.Parent = card

	local metricsLayout = Instance.new("UIListLayout")
	metricsLayout.FillDirection = Enum.FillDirection.Horizontal
	metricsLayout.Padding = UDim.new(0, 7)
	metricsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	metricsLayout.Parent = metricsRow

	local revCell, revStroke, revLabel, revValue = createMetricCell(metricsRow, "Revision", 1)
	local instCell, instStroke, instLabel, instValue = createMetricCell(metricsRow, "Instances", 2)
	local logCell, logStroke, logLabel, logValue = createMetricCell(metricsRow, "Logs", 3)

	local subtitleLabel = Instance.new("TextLabel")
	subtitleLabel.Size = UDim2.new(1, 0, 0, 14)
	subtitleLabel.Position = UDim2.fromOffset(0, 67)
	subtitleLabel.BackgroundTransparency = 1
	subtitleLabel.Font = Enum.Font.RobotoMono
	subtitleLabel.TextSize = 11
	subtitleLabel.TextXAlignment = Enum.TextXAlignment.Left
	subtitleLabel.TextTruncate = Enum.TextTruncate.AtEnd
	subtitleLabel.Text = "ws://127.0.0.1:34873"
	subtitleLabel.Parent = card

	-- 3. Diagnostics banner (hidden when healthy) -----------------------------------------------------------------
	local banner = Instance.new("Frame")
	banner.Name = "Diagnostics"
	banner.LayoutOrder = 3
	banner.AutomaticSize = Enum.AutomaticSize.Y
	banner.Size = UDim2.new(1, 0, 0, 0)
	banner.BorderSizePixel = 0
	banner.ClipsDescendants = true
	banner.Visible = false
	banner.Parent = root
	corner(banner, 6)
	local bannerStroke = stroke(banner, 1)

	local bannerAccent = Instance.new("Frame")
	bannerAccent.Size = UDim2.new(0, 3, 1, 0)
	bannerAccent.BorderSizePixel = 0
	bannerAccent.Parent = banner
	corner(bannerAccent, 2)

	local bannerText = Instance.new("TextLabel")
	bannerText.AutomaticSize = Enum.AutomaticSize.Y
	bannerText.Size = UDim2.new(1, -18, 0, 0)
	bannerText.Position = UDim2.fromOffset(11, 0)
	bannerText.BackgroundTransparency = 1
	bannerText.Font = Enum.Font.GothamMedium
	bannerText.TextSize = 11
	bannerText.LineHeight = 1.15
	bannerText.TextXAlignment = Enum.TextXAlignment.Left
	bannerText.TextYAlignment = Enum.TextYAlignment.Top
	bannerText.TextWrapped = true
	bannerText.Parent = banner
	padding(bannerText, 8, 6, 8, 0)

	-- 4. Controls row ---------------------------------------------------------------------------------------------
	local controls = Instance.new("Frame")
	controls.Name = "Controls"
	controls.LayoutOrder = 4
	controls.Size = UDim2.new(1, 0, 0, 28)
	controls.BackgroundTransparency = 1
	controls.Parent = root

	local controlsLeft = Instance.new("Frame")
	controlsLeft.Size = UDim2.new(1, -96, 1, 0)
	controlsLeft.BackgroundTransparency = 1
	controlsLeft.Parent = controls

	local leftLayout = Instance.new("UIListLayout")
	leftLayout.FillDirection = Enum.FillDirection.Horizontal
	leftLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	leftLayout.Padding = UDim.new(0, 6)
	leftLayout.SortOrder = Enum.SortOrder.LayoutOrder
	leftLayout.Parent = controlsLeft

	local portCaption = Instance.new("TextLabel")
	portCaption.LayoutOrder = 1
	portCaption.AutomaticSize = Enum.AutomaticSize.X
	portCaption.Size = UDim2.new(0, 0, 1, 0)
	portCaption.BackgroundTransparency = 1
	portCaption.Font = Enum.Font.GothamMedium
	portCaption.TextSize = 12
	portCaption.Text = "Port"
	portCaption.Parent = controlsLeft

	local portBox = Instance.new("TextBox")
	portBox.LayoutOrder = 2
	portBox.Size = UDim2.fromOffset(72, 26)
	portBox.ClearTextOnFocus = false
	portBox.BorderSizePixel = 0
	portBox.Font = Enum.Font.RobotoMono
	portBox.TextSize = 12
	portBox.PlaceholderText = "34873"
	portBox.Parent = controlsLeft
	corner(portBox, 5)
	local portStroke = stroke(portBox, 1)

	local pinnedPill = Instance.new("Frame")
	pinnedPill.Name = "PinnedPill"
	pinnedPill.LayoutOrder = 3
	pinnedPill.AutomaticSize = Enum.AutomaticSize.X
	pinnedPill.Size = UDim2.fromOffset(0, 18)
	pinnedPill.BorderSizePixel = 0
	pinnedPill.Visible = false
	pinnedPill.Parent = controlsLeft
	corner(pinnedPill, 4)
	padding(pinnedPill, 0, 6, 0, 6)
	local pinnedStroke = stroke(pinnedPill, 1)

	local pinnedTag = Instance.new("TextLabel")
	pinnedTag.AutomaticSize = Enum.AutomaticSize.X
	pinnedTag.Size = UDim2.new(0, 0, 1, 0)
	pinnedTag.BackgroundTransparency = 1
	pinnedTag.Font = Enum.Font.RobotoMono
	pinnedTag.TextSize = 10
	pinnedTag.Text = "PINNED"
	pinnedTag.Parent = pinnedPill

	local reconnectBtn = Instance.new("TextButton")
	reconnectBtn.Name = "Reconnect"
	reconnectBtn.AnchorPoint = Vector2.new(1, 0.5)
	reconnectBtn.Position = UDim2.new(1, 0, 0.5, 0)
	reconnectBtn.Size = UDim2.fromOffset(88, 26)
	reconnectBtn.BorderSizePixel = 0
	reconnectBtn.AutoButtonColor = true
	reconnectBtn.Font = Enum.Font.GothamMedium
	reconnectBtn.TextSize = 12
	reconnectBtn.Text = "Reconnect"
	reconnectBtn.Parent = controls
	corner(reconnectBtn, 5)
	local reconnectStroke = stroke(reconnectBtn, 1)

	-- 5. Activity log feed (flex-fills all remaining vertical space cleanly) --------------------------------------
	local feedBox = Instance.new("Frame")
	feedBox.Name = "ActivityCard"
	feedBox.LayoutOrder = 5
	feedBox.Size = UDim2.new(1, 0, 0, 0)
	feedBox.BorderSizePixel = 0
	feedBox.ClipsDescendants = true
	feedBox.Parent = root
	flexFill(feedBox)
	corner(feedBox, 7)
	padding(feedBox, 7, 8, 7, 8)
	local feedStroke = stroke(feedBox, 1)

	local feedHeader = Instance.new("TextLabel")
	feedHeader.Size = UDim2.new(1, 0, 0, 13)
	feedHeader.BackgroundTransparency = 1
	feedHeader.Font = Enum.Font.GothamMedium
	feedHeader.TextSize = 10
	feedHeader.TextXAlignment = Enum.TextXAlignment.Left
	feedHeader.Text = "RECENT ACTIVITY"
	feedHeader.Parent = feedBox

	local feedScroll = Instance.new("ScrollingFrame")
	feedScroll.Size = UDim2.new(1, 0, 1, -17)
	feedScroll.Position = UDim2.fromOffset(0, 17)
	feedScroll.BackgroundTransparency = 1
	feedScroll.BorderSizePixel = 0
	feedScroll.ClipsDescendants = true
	feedScroll.ScrollBarThickness = 4
	feedScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	feedScroll.CanvasSize = UDim2.fromOffset(0, 0)
	feedScroll.Parent = feedBox

	local feedLayout = Instance.new("UIListLayout")
	feedLayout.FillDirection = Enum.FillDirection.Vertical
	feedLayout.Padding = UDim.new(0, 2)
	feedLayout.SortOrder = Enum.SortOrder.LayoutOrder
	feedLayout.Parent = feedScroll

	-- Theme management --------------------------------------------------------------------------------------------
	local isDark = true
	local mainTextColor = Color3.new(1, 1, 1)
	local mutedTextColor = Color3.fromRGB(140, 148, 164)
	local lineBorderColor = Color3.fromRGB(54, 60, 72)

	local function applyTheme()
		local theme = settings().Studio.Theme :: any
		local bg = theme:GetColor(Enum.StudioStyleGuideColor.MainBackground)
		local surface = theme:GetColor(Enum.StudioStyleGuideColor.Titlebar)
		local inputBg = theme:GetColor(Enum.StudioStyleGuideColor.InputFieldBackground)
		local btnBg = theme:GetColor(Enum.StudioStyleGuideColor.Button)
		mainTextColor = theme:GetColor(Enum.StudioStyleGuideColor.MainText)
		isDark = (bg.R * 0.299 + bg.G * 0.587 + bg.B * 0.114) < 0.5

		-- Studio 0.749's Dark theme maps SubText == MainText and Border == Titlebar, so derive distinct
		-- muted text and crisp hairline borders directly from the live theme palette.
		mutedTextColor = mainTextColor:Lerp(bg, if isDark then 0.38 else 0.42)
		lineBorderColor = surface:Lerp(mainTextColor, if isDark then 0.14 else 0.18)
		local cellBg = if isDark then surface:Lerp(bg, 0.42) else inputBg
		local cellBorder = surface:Lerp(mainTextColor, if isDark then 0.10 else 0.14)

		root.BackgroundColor3 = bg
		card.BackgroundColor3 = surface
		cardStroke.Color = lineBorderColor
		feedBox.BackgroundColor3 = surface
		feedStroke.Color = lineBorderColor

		for _, cell in { revCell, instCell, logCell } do
			cell.BackgroundColor3 = cellBg
		end
		for _, s in { revStroke, instStroke, logStroke } do
			s.Color = cellBorder
		end
		for _, lbl in
			{ revLabel, instLabel, logLabel, versionLabel, subtitleLabel, placeBadge, feedHeader, pinnedTag }
		do
			lbl.TextColor3 = mutedTextColor
		end
		for _, lbl in { titleLabel, projectLabel, revValue, instValue, logValue, portCaption } do
			lbl.TextColor3 = mainTextColor
		end

		portBox.BackgroundColor3 = inputBg
		portBox.TextColor3 = mainTextColor
		portBox.PlaceholderColor3 = mutedTextColor
		portStroke.Color = lineBorderColor

		pinnedPill.BackgroundColor3 = surface
		pinnedStroke.Color = lineBorderColor

		reconnectBtn.BackgroundColor3 = btnBg
		reconnectBtn.TextColor3 = mainTextColor
		reconnectStroke.Color = lineBorderColor
		feedScroll.ScrollBarImageColor3 = lineBorderColor
	end

	applyTheme()
	local themeConn = settings().Studio.ThemeChanged:Connect(applyTheme)

	local currentPort = 34873
	local currentPinned = false

	local clickConn = button.Click:Connect(function()
		widget.Enabled = not widget.Enabled
		button:SetActive(widget.Enabled)
	end)

	local enabledConn = widget:GetPropertyChangedSignal("Enabled"):Connect(function()
		button:SetActive(widget.Enabled)
	end)

	local focusLostConn = portBox.FocusLost:Connect(function()
		if currentPinned then
			portBox.Text = tostring(currentPort)
			return
		end
		local parsed = tonumber(portBox.Text)
		if parsed and parsed >= 1024 and parsed <= 65535 and math.floor(parsed) == parsed then
			if parsed ~= currentPort then
				callbacks.onPortChanged(parsed)
			end
		else
			portBox.Text = tostring(currentPort)
		end
	end)

	local reconnectConn = reconnectBtn.MouseButton1Click:Connect(function()
		callbacks.onReconnect()
	end)

	local activityLines: { TextLabel } = {}

	local function render(vm: ViewModel)
		currentPort = vm.port
		currentPinned = vm.portPinned
		versionLabel.Text = "v" .. vm.version

		local hasErrors = vm.serverError ~= nil or #vm.lastErrors > 0
		local meta = STATUS_META[vm.state] or STATUS_META["connecting"]
		local showErrPill = hasErrors and (vm.state == "connected" or vm.state == "busy")
		local accent = if showErrPill then ERROR_COLOR else meta.color
		local label = if showErrPill then "Sync Error" else meta.label

		statusDot.BackgroundColor3 = accent
		statusText.Text = label
		statusText.TextColor3 = accent
		pill.BackgroundColor3 = if isDark
			then accent:Lerp(Color3.fromRGB(22, 26, 32), 0.84)
			else accent:Lerp(Color3.fromRGB(255, 255, 255), 0.86)
		pillStroke.Color = accent:Lerp(lineBorderColor, 0.50)

		if vm.state == "connected" or vm.state == "busy" then
			projectLabel.Text = if vm.project ~= "" then vm.project else "Connected"
		elseif vm.state == "disabled" then
			projectLabel.Text = "Sync Disabled"
		elseif vm.state == "refused" then
			projectLabel.Text = "Connection Refused"
		else
			projectLabel.Text = "Waiting for umbilical serve"
		end

		placeBadge.Text = if vm.placeId == 0 then "LOCAL" else `PLACE {vm.placeId}`
		revValue.Text = if vm.revision > 0 then `r{vm.revision}` else "--"
		instValue.Text = if vm.instances > 0 then tostring(vm.instances) else "--"
		logValue.Text = tostring(vm.logsCount)

		if vm.detail ~= "" then
			subtitleLabel.Text = vm.detail
		else
			subtitleLabel.Text = `ws://127.0.0.1:{vm.port}`
		end

		-- Diagnostics banner
		local diagMessage: string? = nil
		local diagColor = ERROR_COLOR
		if vm.state == "disabled" then
			diagMessage = vm.detail
			diagColor = WARN_COLOR
		elseif vm.state == "refused" then
			diagMessage = "Refused: " .. vm.detail
			diagColor = ERROR_COLOR
		elseif vm.serverError then
			diagMessage = "Project error: " .. vm.serverError
			diagColor = ERROR_COLOR
		elseif #vm.lastErrors > 0 then
			diagMessage = `{#vm.lastErrors} apply error(s): {vm.lastErrors[1]}`
			diagColor = ERROR_COLOR
		end

		if diagMessage then
			banner.Visible = true
			bannerText.Text = diagMessage
			bannerText.TextColor3 = mainTextColor
			bannerAccent.BackgroundColor3 = diagColor
			banner.BackgroundColor3 = if isDark
				then diagColor:Lerp(Color3.fromRGB(24, 24, 28), 0.85)
				else diagColor:Lerp(Color3.fromRGB(255, 255, 255), 0.88)
			bannerStroke.Color = diagColor:Lerp(lineBorderColor, 0.45)
		else
			banner.Visible = false
		end

		if not portBox:IsFocused() then
			portBox.Text = tostring(vm.port)
		end
		portBox.TextEditable = not vm.portPinned
		pinnedPill.Visible = vm.portPinned
		reconnectBtn.Visible = vm.state ~= "disabled"

		-- Activity feed (newest first)
		local needed = #vm.activity
		for i = 1, needed do
			local existing = activityLines[i]
			local line: TextLabel
			if existing then
				line = existing
			else
				local created = Instance.new("TextLabel")
				created.Size = UDim2.new(1, -6, 0, 15)
				created.BackgroundTransparency = 1
				created.Font = Enum.Font.RobotoMono
				created.TextSize = 11
				created.TextXAlignment = Enum.TextXAlignment.Left
				created.TextTruncate = Enum.TextTruncate.AtEnd
				created.Parent = feedScroll
				activityLines[i] = created
				line = created
			end
			local entry = vm.activity[needed - i + 1]
			line.LayoutOrder = i
			line.Visible = true
			line.Text = `{entry.time}  {entry.text}`
			if entry.level == "error" then
				line.TextColor3 = ERROR_COLOR
			elseif entry.level == "warn" then
				line.TextColor3 = WARN_COLOR
			elseif entry.level == "ok" then
				line.TextColor3 = OK_COLOR
			else
				line.TextColor3 = mutedTextColor
			end
		end
		for i = needed + 1, #activityLines do
			activityLines[i].Visible = false
		end

		button:SetActive(widget.Enabled)
	end

	return {
		render = render,
		setOpen = function(open: boolean)
			widget.Enabled = open
			button:SetActive(open)
		end,
		destroy = function()
			iconLoadedConn:Disconnect()
			themeConn:Disconnect()
			clickConn:Disconnect()
			enabledConn:Disconnect()
			focusLostConn:Disconnect()
			reconnectConn:Disconnect()
		end,
	}
end

return UI
