--!strict
-- Runs inside Studio (official CLI, RunScript task, command bar permissions) for tests/studio.luau. For each step
-- the harness serves, it waits until the Umbilical plugin has acknowledged the expected revision on the umbilical
-- server, then reports what the open place really holds for the expected tree: classes, the listed properties
-- (encoded as on the wire) and unexpected children. The harness compares that with the files.

local HttpService = game:GetService("HttpService")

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
		return { Number = value }
	elseif kind == "EnumItem" then
		return { Enum = enumParts(value) }
	elseif kind == "Vector2" or kind == "Vector2int16" then
		return { [kind] = { value.X, value.Y } }
	elseif kind == "Vector3" or kind == "Vector3int16" then
		return { [kind] = { value.X, value.Y, value.Z } }
	elseif kind == "Color3" then
		return { Color3 = { value.R, value.G, value.B } }
	elseif kind == "CFrame" then
		return { CFrame = { value:GetComponents() } }
	elseif kind == "UDim" then
		return { UDim = { value.Scale, value.Offset } }
	elseif kind == "UDim2" then
		return { UDim2 = { value.X.Scale, value.X.Offset, value.Y.Scale, value.Y.Offset } }
	elseif kind == "NumberRange" then
		return { NumberRange = { value.Min, value.Max } }
	elseif kind == "Rect" then
		return { Rect = { value.Min.X, value.Min.Y, value.Max.X, value.Max.Y } }
	elseif kind == "BrickColor" then
		return { BrickColor = value.Number }
	elseif kind == "NumberSequence" then
		local out = {}
		for _, k in value.Keypoints do
			table.insert(out, { k.Time, k.Value, k.Envelope })
		end
		return { NumberSequence = out }
	elseif kind == "ColorSequence" then
		local out = {}
		for _, k in value.Keypoints do
			table.insert(out, { k.Time, k.Value.R, k.Value.G, k.Value.B })
		end
		return { ColorSequence = out }
	elseif kind == "Font" then
		return { Font = { value.Family, value.Weight.Name, value.Style.Name } }
	elseif kind == "PhysicalProperties" then
		return {
			PhysicalProperties = {
				value.Density,
				value.Friction,
				value.Elasticity,
				value.FrictionWeight,
				value.ElasticityWeight,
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
		if step.action == "checkPinnedPort" then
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
			local disabledTitle = if titleLabel and titleLabel:IsA("TextLabel") then titleLabel.Text else ""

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
				disabledTitle = disabledTitle,
				reconnected = reconnected,
				reenabledTitle = reenabledTitle,
				pinnedPortAfterWsReset = workspace:GetAttribute("UmbilicalPort"),
			})
		elseif step.action == "testLayoutDivider" then
			local widget = findPluginWidget()
			if widget then
				widget.Enabled = true
				task.wait(0.1)
			end
			local root = if widget then widget:FindFirstChild("Root") else nil
			local divider = if widget then widget:FindFirstChild("PaneDivider", true) else nil
			local reconnectBtn = if widget then widget:FindFirstChild("Reconnect", true) else nil
			local shortVisible: boolean? = nil
			local wideVisible: boolean? = nil
			local narrowReconnectText = ""
			if root and root:IsA("GuiObject") and divider and divider:IsA("GuiObject") then
				root.Size = UDim2.fromOffset(210, 320)
				task.wait(0.1)
				narrowReconnectText = if reconnectBtn and reconnectBtn:IsA("TextButton")
					then reconnectBtn.Text
					else ""
				root.Size = UDim2.fromOffset(300, 110)
				task.wait(0.1)
				shortVisible = divider.Visible
				root.Size = UDim2.fromOffset(600, 180)
				task.wait(0.1)
				wideVisible = divider.Visible
				root.Size = UDim2.fromScale(1, 1)
				task.wait(0.05)
			end
			post(HARNESS .. "/report", {
				step = step.step,
				shortVisible = shortVisible,
				wideVisible = wideVisible,
				narrowReconnectText = narrowReconnectText,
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
