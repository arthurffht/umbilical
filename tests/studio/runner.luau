--!strict
-- Runs inside Studio (official CLI, RunScript task, command bar permissions) for tests/studio.luau. For each step
-- the harness serves, it waits until the Umbilical plugin has acknowledged the expected revision on the umbilical
-- server, then reports what the open place really holds for the expected tree: classes, the listed properties
-- (encoded as on the wire) and unexpected children. The harness compares that with the files.

local HttpService = game:GetService("HttpService")
local Selection = game:GetService("Selection")

local HARNESS = "http://127.0.0.1:__HARNESS_PORT__"
local SERVER = "http://127.0.0.1:__SERVER_PORT__"
local MARK = "[UMBILICAL-TEST]"

pcall(function()
	HttpService.HttpEnabled = true
end)

local function emit(text: string)
	print(MARK .. " " .. text)
end

local function get(url: string): any
	local ok, body = pcall(HttpService.GetAsync, HttpService, url, true)
	if not ok then
		return nil
	end
	local decoded, value = pcall(HttpService.JSONDecode, HttpService, body)
	return if decoded then value else nil
end

local function post(url: string, value: any)
	pcall(
		HttpService.PostAsync,
		HttpService,
		url,
		HttpService:JSONEncode(value),
		Enum.HttpContentType.ApplicationJson
	)
end

local function enumParts(item: EnumItem): { string }
	return { tostring(item.EnumType), item.Name }
end

local function num(n: number): number | string
	if n ~= n then
		return "nan"
	elseif n == math.huge then
		return "inf"
	elseif n == -math.huge then
		return "-inf"
	end
	return n
end

local function encode(value: any, name: string): any
	if name == "Attributes" then
		local out = {}
		for key, attribute in value do
			out[key] = encode(attribute, "")
		end
		return { Attributes = out }
	elseif name == "Tags" then
		return { Tags = value }
	end
	local kind = typeof(value)
	if kind == "string" then
		return { String = value }
	elseif kind == "boolean" then
		return { Bool = value }
	elseif kind == "number" then
		return { Number = num(value) }
	elseif kind == "EnumItem" then
		return { Enum = enumParts(value) }
	elseif kind == "Vector2" then
		return { Vector2 = { num(value.X), num(value.Y) } }
	elseif kind == "Vector2int16" then
		return { Vector2int16 = { value.X, value.Y } }
	elseif kind == "Vector3" then
		return { Vector3 = { num(value.X), num(value.Y), num(value.Z) } }
	elseif kind == "Vector3int16" then
		return { Vector3int16 = { value.X, value.Y, value.Z } }
	elseif kind == "Color3" then
		return { Color3 = { num(value.R), num(value.G), num(value.B) } }
	elseif kind == "CFrame" then
		local c = { value:GetComponents() }
		for i, comp in c do
			c[i] = num(comp)
		end
		return { CFrame = c }
	elseif kind == "UDim" then
		return { UDim = { num(value.Scale), num(value.Offset) } }
	elseif kind == "UDim2" then
		return { UDim2 = { num(value.X.Scale), num(value.X.Offset), num(value.Y.Scale), num(value.Y.Offset) } }
	elseif kind == "NumberRange" then
		return { NumberRange = { num(value.Min), num(value.Max) } }
	elseif kind == "Rect" then
		return { Rect = { num(value.Min.X), num(value.Min.Y), num(value.Max.X), num(value.Max.Y) } }
	elseif kind == "BrickColor" then
		return { BrickColor = value.Number }
	elseif kind == "NumberSequence" then
		local out = {}
		for _, k in value.Keypoints do
			table.insert(out, { num(k.Time), num(k.Value), num(k.Envelope) })
		end
		return { NumberSequence = out }
	elseif kind == "ColorSequence" then
		local out = {}
		for _, k in value.Keypoints do
			table.insert(out, { num(k.Time), num(k.Value.R), num(k.Value.G), num(k.Value.B) })
		end
		return { ColorSequence = out }
	elseif kind == "Font" then
		return { Font = { value.Family, value.Weight.Name, value.Style.Name } }
	elseif kind == "PhysicalProperties" then
		return {
			PhysicalProperties = {
				num(value.Density),
				num(value.Friction),
				num(value.Elasticity),
				num(value.FrictionWeight),
				num(value.ElasticityWeight),
			},
		}
	elseif kind == "Content" then
		return { Content = value.Uri or "" }
	elseif kind == "Axes" then
		local axes = {}
		for _, axis in { "X", "Y", "Z" } do
			if value[axis] then
				table.insert(axes, axis)
			end
		end
		return { Axes = axes }
	elseif kind == "Faces" then
		local faces = {}
		for _, face in { "Right", "Top", "Back", "Left", "Bottom", "Front" } do
			if value[face] then
				table.insert(faces, face)
			end
		end
		return { Faces = faces }
	elseif kind == "Ray" then
		return {
			Ray = {
				value.Origin.X,
				value.Origin.Y,
				value.Origin.Z,
				value.Direction.X,
				value.Direction.Y,
				value.Direction.Z,
			},
		}
	elseif kind == "Instance" then
		return { Ref = (value :: Instance):GetFullName() }
	elseif kind == "nil" then
		return { Nil = true }
	end
	return { Unknown = kind }
end

local function read(instance: Instance, name: string): any
	if name == "Attributes" then
		return encode(instance:GetAttributes(), name)
	elseif name == "Tags" then
		return encode(instance:GetTags(), name)
	end
	local ok, value = pcall(function()
		return (instance :: any)[name]
	end)
	return if ok then encode(value, name) else { Unreadable = tostring(value) }
end

-- `expected`: { name, className, properties = { names }, strict, children }.
local function report(instance: Instance, expected: any): any
	local out =
		{ name = instance.Name, className = instance.ClassName, properties = {}, children = {}, extra = {} }
	for _, name in expected.properties do
		out.properties[name] = read(instance, name)
	end
	local claimed: { [Instance]: boolean } = {}
	for _, child in expected.children do
		local found: Instance? = nil
		for _, candidate in instance:GetChildren() do
			if
				not claimed[candidate]
				and candidate.Name == child.name
				and candidate.ClassName == child.className
			then
				found = candidate
				break
			end
		end
		if found then
			claimed[found] = true
			table.insert(out.children, report(found, child))
		else
			table.insert(out.children, { name = child.name, className = child.className, missing = true })
		end
	end
	for _, candidate in instance:GetChildren() do
		if not claimed[candidate] then
			table.insert(out.extra, candidate.Name)
		end
	end
	return out
end

local function ackedAt(baseUrl: string, revision: number): boolean
	local status = get(baseUrl .. "/status")
	if not status then
		return false
	end
	for _, client in status.clients do
		if (client.ackedRevision or 0) >= revision then
			return true
		end
	end
	return false
end

local function findPluginWidget(): DockWidgetPluginGui?
	local guiService = game:GetService("PluginGuiService")
	local found = guiService:FindFirstChild("Umbilical")
	if found and found:IsA("DockWidgetPluginGui") then
		return found
	end
	return nil
end

local function clickButton(_widget: DockWidgetPluginGui, btn: GuiButton)
	btn:SetAttribute("TestClick", true)
	task.wait(0.08)
end

local function reportPublishedPlace(step: any)
	local widget = findPluginWidget()
	local started = os.clock()
	while not widget and os.clock() - started < 15 do
		task.wait(0.05)
		widget = findPluginWidget()
	end
	if not widget then
		post(HARNESS .. "/report", { step = step.step, error = "no Umbilical widget" })
		return
	end
	widget.Enabled = true
	local banner = widget:FindFirstChild("Diagnostics", true) :: Frame
	local message = banner:FindFirstChild("Message") :: TextLabel
	local once = banner:FindFirstChild("CalloutAction") :: TextButton
	local always = banner:FindFirstChild("CalloutSecondary") :: TextButton
	local forget = widget:FindFirstChild("ForgetBtn", true) :: TextButton
	local reconnect = widget:FindFirstChild("Reconnect", true) :: GuiButton
	local markerRoot = game:GetService("ReplicatedStorage")
	local clicks = 0
	if step.mode == "remember" and banner.Visible and always.Visible then
		clickButton(widget, always)
		clicks += 1
	elseif step.mode == "forget" then
		clickButton(widget, forget)
		clickButton(widget, reconnect)
		clicks += 2
	end

	local status: any = nil
	local clientCount = -1
	local ackedRevision = 0
	local prompted = false
	local waitingForConsentSince: number? = nil
	local waited = os.clock()
	repeat
		status = get(SERVER .. "/status")
		clientCount = if status then #status.clients else -1
		ackedRevision = 0
		for _, client in (if status then status.clients else {}) do
			if client.inSync then
				ackedRevision = client.ackedRevision
			end
		end
		local consent = banner.Visible and once.Visible and once.Text == "Sync once"
		prompted = prompted or consent
		if step.mode == "resume" then
			if ackedRevision > 0 or consent then
				break
			end
		elseif step.mode == "remember" then
			if ackedRevision > 0 then
				break
			end
		elseif status then
			if clientCount > 0 then
				break
			end
			-- Give an unsolicited start time to reach /status even if the callout rendered first.
			waitingForConsentSince = if consent then waitingForConsentSince or os.clock() else nil
			if waitingForConsentSince and os.clock() - waitingForConsentSince >= 0.25 then
				break
			end
		end
		task.wait(0.05)
	until os.clock() - waited >= 15

	local result = {
		step = step.step,
		calloutVisible = banner.Visible,
		message = if banner.Visible then message.Text else "",
		once = if banner.Visible and once.Visible then once.Text else "",
		always = if banner.Visible and always.Visible then always.Text else "",
		forgetVisible = forget.Visible,
		markerPresent = markerRoot:FindFirstChild("PublishedPairingMarker") ~= nil,
		clientCount = clientCount,
		ackedRevision = ackedRevision,
		prompted = prompted,
		clicks = clicks,
	}
	if step.mode == "forget" then
		-- Let Studio finish closing the test widget before RunScript asks it to quit.
		widget.Enabled = false
		task.wait(0.25)
	end
	post(HARNESS .. "/report", result)
end

emit("started")
local started = os.clock()
local lastStep = -1
while os.clock() - started < 600 do
	local step = get(HARNESS .. "/step")
	if step == nil then
		task.wait(0.2)
		continue
	end
	if step.done then
		break
	end
	if step.ready and step.step ~= lastStep then
		lastStep = step.step
		if step.action == "publishedPlace" then
			reportPublishedPlace(step)
		elseif step.action == "checkPinnedPort" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.15)
			end
			local portBox = if widget then widget:FindFirstChild("PortInput", true) else nil
			local pinHintRow = if widget then widget:FindFirstChild("PinHintRow", true) else nil
			local pinHint = if widget then widget:FindFirstChild("PinHint", true) else nil
			local unpinBtn = if widget then widget:FindFirstChild("Unpin", true) else nil
			local initialText = if portBox and portBox:IsA("TextBox") then portBox.Text else ""
			local initialEditable = if portBox and portBox:IsA("TextBox") then portBox.TextEditable else nil
			local pinHintVisible = if pinHintRow and pinHintRow:IsA("GuiObject")
				then pinHintRow.Visible
				else false
			local pinHintText = if pinHint and pinHint:IsA("TextLabel") then pinHint.Text else ""
			local unpinVisible = if unpinBtn and unpinBtn:IsA("GuiObject") then unpinBtn.Visible else false
			local afterEditText = ""
			if portBox and portBox:IsA("TextBox") then
				portBox:CaptureFocus()
				portBox.Text = tostring(step.tryPort)
				portBox:ReleaseFocus(true)
				task.wait(0.1)
				afterEditText = portBox.Text
			end
			post(HARNESS .. "/report", {
				step = step.step,
				hasWidget = widget ~= nil,
				initialText = initialText,
				initialEditable = initialEditable,
				pinHintVisible = pinHintVisible,
				pinHintText = pinHintText,
				unpinVisible = unpinVisible,
				afterEditText = afterEditText,
			})
		elseif step.action == "testDisableAttribute" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
			end
			local titleLabel = if widget then widget:FindFirstChild("ProjectTitle", true) else nil
			workspace:SetAttribute("UmbilicalDisableSync", true)
			local t0 = os.clock()
			while os.clock() - t0 < 5 do
				local status = get(SERVER .. "/status")
				if status and #status.clients == 0 then
					break
				end
				task.wait(0.05)
			end
			local statusDisabled = get(SERVER .. "/status")
			local disabledClientCount = if statusDisabled then #statusDisabled.clients else -1
			local statusLabel = if widget then widget:FindFirstChild("StatusValue", true) else nil
			task.wait(0.1)
			local disabledStatus = if statusLabel and statusLabel:IsA("TextLabel")
				then statusLabel.Text
				else ""

			workspace:SetAttribute("UmbilicalDisableSync", nil)
			local t1 = os.clock()
			while not ackedAt(SERVER, step.expectedRevision) and os.clock() - t1 < 10 do
				task.wait(0.05)
			end
			local reconnected = ackedAt(SERVER, step.expectedRevision)
			task.wait(0.1)
			local reenabledTitle = if titleLabel and titleLabel:IsA("TextLabel") then titleLabel.Text else ""
			post(HARNESS .. "/report", {
				step = step.step,
				disabledClientCount = disabledClientCount,
				disabledStatus = disabledStatus,
				reconnected = reconnected,
				reenabledTitle = reenabledTitle,
				pinnedPortAfterWsReset = workspace:GetAttribute("UmbilicalPort"),
			})
		elseif step.action == "testLayoutDivider" then
			-- The layout follows the panel size through StyleQuery rules: read the styled values.
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.1)
			end
			local root = if widget then widget:FindFirstChild("Root") else nil
			local divider = if widget then widget:FindFirstChild("PaneDivider", true) else nil
			local version = if widget then widget:FindFirstChild("Version", true) else nil
			local side = if widget then widget:FindFirstChild("Side", true) else nil
			local feed = if widget then widget:FindFirstChild("Feed", true) else nil
			local function styled(object: Instance?, property: string): any
				if not object then
					return nil
				end
				local ok, value = pcall(function()
					return (object :: any):GetStyled(property)
				end)
				return if ok then value else nil
			end
			local tinyVersionVisible: boolean? = nil
			local shortVisible: boolean? = nil
			local shortFeedVisible: boolean? = nil
			local wideVisible: boolean? = nil
			local wideSideBySide: boolean? = nil
			if
				root
				and root:IsA("GuiObject")
				and divider
				and side
				and feed
				and feed:IsA("GuiObject")
				and side:IsA("GuiObject")
			then
				root.Size = UDim2.fromOffset(210, 320)
				task.wait(0.15)
				tinyVersionVisible = styled(version, "Visible")
				root.Size = UDim2.fromOffset(300, 110)
				task.wait(0.15)
				shortVisible = styled(divider, "Visible")
				shortFeedVisible = styled(feed, "Visible")
				root.Size = UDim2.fromOffset(600, 180)
				task.wait(0.15)
				wideVisible = styled(divider, "Visible")
				wideSideBySide = feed.AbsolutePosition.X > side.AbsolutePosition.X + 100
					and math.abs(feed.AbsolutePosition.Y - side.AbsolutePosition.Y) < 2
				root.Size = UDim2.fromScale(1, 1)
				task.wait(0.05)
			end
			post(HARNESS .. "/report", {
				step = step.step,
				tinyVersionVisible = tinyVersionVisible,
				shortVisible = shortVisible,
				shortFeedVisible = shortFeedVisible,
				wideVisible = wideVisible,
				wideSideBySide = wideSideBySide,
			})
		elseif step.action == "readUiState" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.1)
			end
			if step.waitText then
				local startedWait = os.clock()
				while os.clock() - startedWait < 8 do
					local diag = if widget then widget:FindFirstChild("Diagnostics", true) else nil
					local msg = if diag then diag:FindFirstChild("Message") else nil
					if
						diag
						and diag:IsA("GuiObject")
						and diag.Visible == (step.expectDiagVisible == true)
					then
						if
							step.waitText == ""
							or (
								msg
								and msg:IsA("TextLabel")
								and string.find(msg.Text, step.waitText, 1, true)
							)
						then
							break
						end
					end
					task.wait(0.05)
				end
			end
			local diag = if widget then widget:FindFirstChild("Diagnostics", true) else nil
			local diagMsg = if diag then diag:FindFirstChild("Message") else nil
			local statusVal = if widget then widget:FindFirstChild("StatusValue", true) else nil
			local titleLabel = if widget then widget:FindFirstChild("ProjectTitle", true) else nil
			local lastSyncLabel = if widget then widget:FindFirstChild("LastSyncValue", true) else nil
			local telemetryLabel = if widget then widget:FindFirstChild("TelemetryValue", true) else nil
			post(HARNESS .. "/report", {
				step = step.step,
				diagVisible = if diag and diag:IsA("GuiObject") then diag.Visible else nil,
				diagText = if diagMsg and diagMsg:IsA("TextLabel") then diagMsg.Text else "",
				statusText = if statusVal and statusVal:IsA("TextLabel") then statusVal.Text else "",
				titleText = if titleLabel and titleLabel:IsA("TextLabel") then titleLabel.Text else "",
				lastSyncText = if lastSyncLabel and lastSyncLabel:IsA("TextLabel")
					then lastSyncLabel.Text
					else "",
				telemetryText = if telemetryLabel and telemetryLabel:IsA("TextLabel")
					then telemetryLabel.Text
					else "",
			})
		elseif step.action == "openScriptDoc" then
			local scriptEditor = game:GetService("ScriptEditorService")
			local util = game:GetService("ReplicatedStorage"):FindFirstChild("Shared")
			local target = if util then util:FindFirstChild("Util") else nil
			local opened = false
			if target and target:IsA("LuaSourceContainer") then
				local okOpen = pcall(function()
					scriptEditor:OpenScriptDocumentAsync(target)
				end)
				opened = okOpen and scriptEditor:FindScriptDocument(target) ~= nil
			end
			post(HARNESS .. "/report", {
				step = step.step,
				opened = opened,
			})
		elseif step.action == "pauseSync" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.1)
			end
			local pauseBtn = if widget then widget:FindFirstChild("PauseBtn", true) else nil
			local statusVal = if widget then widget:FindFirstChild("StatusValue", true) else nil
			if widget and pauseBtn and pauseBtn:IsA("TextButton") then
				clickButton(widget, pauseBtn)
			end
			post(HARNESS .. "/report", {
				step = step.step,
				pauseBtnText = if pauseBtn then pauseBtn:GetAttribute("Label") else "",
				statusText = if statusVal and statusVal:IsA("TextLabel") then statusVal.Text else "",
			})
		elseif step.action == "checkPausedAndResume" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.1)
			end
			local pauseBtn = if widget then widget:FindFirstChild("PauseBtn", true) else nil
			local statusVal = if widget then widget:FindFirstChild("StatusValue", true) else nil
			local util = game:GetService("ReplicatedStorage"):FindFirstChild("Shared")
			local utilInst = if util then util:FindFirstChild("Util") else nil
			local sourceWhilePaused = if utilInst and utilInst:IsA("LuaSourceContainer")
				then utilInst.Source
				else ""
			local statusWhilePaused = if statusVal and statusVal:IsA("TextLabel") then statusVal.Text else ""
			if widget and pauseBtn and pauseBtn:IsA("TextButton") then
				clickButton(widget, pauseBtn)
			end
			local t0 = os.clock()
			while not ackedAt(SERVER, step.expectedRevision) and os.clock() - t0 < 12 do
				task.wait(0.05)
			end
			local resumedAcked = ackedAt(SERVER, step.expectedRevision)
			task.wait(0.1)
			local sourceAfterResume = if utilInst and utilInst:IsA("LuaSourceContainer")
				then utilInst.Source
				else ""
			local statusAfterResume = if statusVal and statusVal:IsA("TextLabel") then statusVal.Text else ""
			post(HARNESS .. "/report", {
				step = step.step,
				sourceWhilePaused = sourceWhilePaused,
				statusWhilePaused = statusWhilePaused,
				resumedAcked = resumedAcked,
				sourceAfterResume = sourceAfterResume,
				statusAfterResume = statusAfterResume,
				pauseBtnText = if pauseBtn then pauseBtn:GetAttribute("Label") else "",
			})
		elseif step.action == "testHistory" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.1)
			end
			local tabHist = if widget then widget:FindFirstChild("TabHistory", true) else nil
			local histList = if widget then widget:FindFirstChild("HistoryList", true) else nil
			local scroll = if widget then widget:FindFirstChild("ActivityScroll", true) else nil
			if scroll and scroll:IsA("ScrollingFrame") then
				scroll.CanvasPosition = Vector2.new(0, 0)
			end
			if widget and tabHist and tabHist:IsA("TextButton") then
				clickButton(widget, tabHist)
			end
			local newestRow: Frame? = nil
			local rowCount = 0
			if histList then
				for _, child in histList:GetChildren() do
					if child:IsA("Frame") and child.Name == "HistoryRow" and child.Visible then
						rowCount += 1
						if not newestRow or child.LayoutOrder < newestRow.LayoutOrder then
							newestRow = child
						end
					end
				end
			end
			local headerText = ""
			local pathsVisibleBefore = true
			local pathsVisibleAfter = false
			local pathsText = ""
			if widget and newestRow then
				local hdr = newestRow:FindFirstChild("HistoryHeader")
				local paths = newestRow:FindFirstChild("HistoryPaths")
				if hdr and hdr:IsA("TextButton") and paths and paths:IsA("TextLabel") then
					headerText = hdr.Text
					pathsVisibleBefore = paths.Visible
					clickButton(widget, hdr)
					pathsVisibleAfter = paths.Visible
					pathsText = paths.Text
				end
			end
			local histListVisible = if histList and histList:IsA("GuiObject") then histList.Visible else false
			local tabAct = if widget then widget:FindFirstChild("TabActivity", true) else nil
			if widget and tabAct and tabAct:IsA("TextButton") then
				clickButton(widget, tabAct)
			end
			post(HARNESS .. "/report", {
				step = step.step,
				histListVisible = histListVisible,
				rowCount = rowCount,
				headerText = headerText,
				pathsVisibleBefore = pathsVisibleBefore,
				pathsVisibleAfter = pathsVisibleAfter,
				pathsText = pathsText,
			})
		elseif step.action == "testErrorDetails" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.1)
			end
			Selection:Set({})
			local tabErr = if widget then widget:FindFirstChild("TabErrors", true) else nil
			local errList = if widget then widget:FindFirstChild("ErrorsList", true) else nil
			local scroll = if widget then widget:FindFirstChild("ActivityScroll", true) else nil
			if scroll and scroll:IsA("ScrollingFrame") then
				scroll.CanvasPosition = Vector2.new(0, 0)
			end
			if widget and tabErr and tabErr:IsA("TextButton") then
				clickButton(widget, tabErr)
			end
			local firstErrRow: TextButton? = nil
			local errRowCount = 0
			if errList then
				for _, child in errList:GetChildren() do
					if child:IsA("TextButton") and child.Name == "ErrorRow" and child.Visible then
						errRowCount += 1
						if not firstErrRow or child.LayoutOrder < firstErrRow.LayoutOrder then
							firstErrRow = child
						end
					end
				end
			end
			local errMsgText = ""
			local errHintText = ""
			if widget and firstErrRow then
				local msgLbl = firstErrRow:FindFirstChild("ErrorMsg")
				local hintLbl = firstErrRow:FindFirstChild("ErrorHint")
				errMsgText = if msgLbl and msgLbl:IsA("TextLabel") then msgLbl.Text else ""
				errHintText = if hintLbl and hintLbl:IsA("TextLabel") then hintLbl.Text else ""
				clickButton(widget, firstErrRow)
			end
			local selected = Selection:Get()
			local selectedPath = if #selected > 0 then selected[1]:GetFullName() else ""
			local errListVisible = if errList and errList:IsA("GuiObject") then errList.Visible else false
			local tabAct = if widget then widget:FindFirstChild("TabActivity", true) else nil
			if widget and tabAct and tabAct:IsA("TextButton") then
				clickButton(widget, tabAct)
			end
			post(HARNESS .. "/report", {
				step = step.step,
				errListVisible = errListVisible,
				errRowCount = errRowCount,
				errMsgText = errMsgText,
				errHintText = errHintText,
				selectedPath = selectedPath,
			})
		elseif step.action == "testDisableToggle" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.1)
			end
			local disableBtn = if widget then widget:FindFirstChild("DisableBtn", true) else nil
			local confirmRow = if widget then widget:FindFirstChild("DisableConfirmRow", true) else nil
			local confirmBtn = if widget then widget:FindFirstChild("ConfirmDisable", true) else nil
			if widget and disableBtn and disableBtn:IsA("TextButton") then
				clickButton(widget, disableBtn)
			end
			local confirmVisible = if confirmRow and confirmRow:IsA("GuiObject")
				then confirmRow.Visible
				else false
			local attrBeforeConfirm = workspace:GetAttribute("UmbilicalDisableSync")
			if widget and confirmBtn and confirmBtn:IsA("TextButton") then
				clickButton(widget, confirmBtn)
			end
			local t0 = os.clock()
			while os.clock() - t0 < 5 do
				local st = get(SERVER .. "/status")
				if st and #st.clients == 0 then
					break
				end
				task.wait(0.05)
			end
			local stDisabled = get(SERVER .. "/status")
			local disabledClientCount = if stDisabled then #stDisabled.clients else -1
			local attrAfterConfirm = workspace:GetAttribute("UmbilicalDisableSync")
			-- While sync is off, the callout offers to turn it back on.
			task.wait(0.1)
			local enableBtn = if widget then widget:FindFirstChild("CalloutAction", true) else nil
			local btnTextWhileDisabled = if enableBtn and enableBtn:IsA("TextButton")
				then enableBtn.Text
				else ""
			if widget and enableBtn and enableBtn:IsA("TextButton") then
				clickButton(widget, enableBtn)
			end
			local t1 = os.clock()
			while not ackedAt(SERVER, step.expectedRevision) and os.clock() - t1 < 12 do
				task.wait(0.05)
			end
			local reconnected = ackedAt(SERVER, step.expectedRevision)
			task.wait(0.1)
			local attrAfterEnable = workspace:GetAttribute("UmbilicalDisableSync")
			local btnTextAfterEnable = if disableBtn and disableBtn:IsA("TextButton")
				then disableBtn.Text
				else ""
			post(HARNESS .. "/report", {
				step = step.step,
				confirmVisible = confirmVisible,
				attrBeforeConfirm = attrBeforeConfirm,
				attrAfterConfirm = attrAfterConfirm,
				disabledClientCount = disabledClientCount,
				btnTextWhileDisabled = btnTextWhileDisabled,
				reconnected = reconnected,
				attrAfterEnable = attrAfterEnable,
				btnTextAfterEnable = btnTextAfterEnable,
			})
		elseif step.action == "portSwitch" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
			end
			workspace:SetAttribute("UmbilicalPort", nil)
			task.wait(0.15)
			local portBox = if widget then widget:FindFirstChild("PortInput", true) else nil
			local pinHintRow = if widget then widget:FindFirstChild("PinHintRow", true) else nil
			local unpinBtn = if widget then widget:FindFirstChild("Unpin", true) else nil
			local unpinnedEditable = if portBox and portBox:IsA("TextBox") then portBox.TextEditable else nil
			local unpinnedHintVisible = if pinHintRow and pinHintRow:IsA("GuiObject")
				then pinHintRow.Visible
				else true
			local unpinnedBtnVisible = if unpinBtn and unpinBtn:IsA("GuiObject")
				then unpinBtn.Visible
				else true
			local t0 = os.clock()
			if portBox and portBox:IsA("TextBox") then
				portBox:CaptureFocus()
				portBox.Text = tostring(step.newPort)
				portBox:ReleaseFocus(true)
			end
			local targetUrl = `http://127.0.0.1:{step.newPort}`
			while not ackedAt(targetUrl, step.expectedRevision) and os.clock() - t0 < 12 do
				task.wait(0.05)
			end
			local ok = ackedAt(targetUrl, step.expectedRevision)
			local elapsed = os.clock() - t0
			local oldClientCount = -1
			if step.oldPort then
				local oldUrl = `http://127.0.0.1:{step.oldPort}`
				local dropWait = os.clock()
				while os.clock() - dropWait < 5 do
					local stOld = get(oldUrl .. "/status")
					if stOld and #stOld.clients == 0 then
						break
					end
					task.wait(0.05)
				end
				local stOld = get(oldUrl .. "/status")
				oldClientCount = if stOld then #stOld.clients else -1
			end
			local finalText = if portBox and portBox:IsA("TextBox") then portBox.Text else ""
			post(HARNESS .. "/report", {
				step = step.step,
				acked = ok,
				seconds = elapsed,
				oldClientCount = oldClientCount,
				unpinnedEditable = unpinnedEditable,
				unpinnedHintVisible = unpinnedHintVisible,
				unpinnedBtnVisible = unpinnedBtnVisible,
				finalText = finalText,
				tree = report(game, step.expected),
			})
		else
			local serverUrl = if step.port then `http://127.0.0.1:{step.port}` else SERVER
			local waited = os.clock()
			while not ackedAt(serverUrl, step.revision) and os.clock() - waited < 20 do
				task.wait(0.1)
			end
			local ok = ackedAt(serverUrl, step.revision)
			local targetRoot: Instance? = game
			if step.mount == "ServerStorage" then
				local serverStorage = game:GetService("ServerStorage")
				local found: Instance? = nil
				for _, child in serverStorage:GetChildren() do
					if child.Name == step.expected.name and child.ClassName == step.expected.className then
						found = child
						break
					end
				end
				targetRoot = found
			end
			local treeReport = if targetRoot
				then report(targetRoot, step.expected)
				else { name = step.expected.name, className = step.expected.className, missing = true }
			post(HARNESS .. "/report", {
				step = step.step,
				acked = ok,
				seconds = os.clock() - waited,
				tree = treeReport,
			})
		end
	end
	task.wait(0.1)
end
emit("done")
