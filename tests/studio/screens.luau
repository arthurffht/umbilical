--!strict
-- Runs inside Studio for scripts/screenshots.luau: plays the scenes the harness serves on the Umbilical panel (theme,
-- clicks, port) and acknowledges each one, so the harness can capture the panel's window. The theme is the panel's
-- TestTheme attribute: setting settings().Studio.Theme from this script crashes Studio (HardAssert "not on UI
-- thread"), and would change your own preference.

local HttpService = game:GetService("HttpService")

local HARNESS = "http://127.0.0.1:__HARNESS_PORT__"

pcall(function()
	HttpService.HttpEnabled = true
end)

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

local function widget(): DockWidgetPluginGui?
	local found = game:GetService("PluginGuiService"):FindFirstChild("Umbilical")
	return if found and found:IsA("DockWidgetPluginGui") then found else nil
end

local function find(name: string): Instance?
	local panel = widget()
	return if panel then panel:FindFirstChild(name, true) else nil
end

local function click(target: Instance?)
	if target then
		target:SetAttribute("TestClick", true)
		task.wait(0.1)
	end
end

local function run(action: any): any
	if action.kind == "theme" then
		local panel = widget()
		if panel then
			panel:SetAttribute("TestTheme", action.name)
		end
		return panel ~= nil
	elseif action.kind == "open" or action.kind == "hide" then
		local panel = widget()
		if panel then
			panel.Enabled = action.kind == "open"
		end
		return panel ~= nil
	elseif action.kind == "click" then
		local target = find(action.target)
		click(target)
		return target ~= nil
	elseif action.kind == "expandHistory" then
		local historyList = find("HistoryList")
		local newest: Instance? = nil
		local order = math.huge
		local rows: { Instance } = if historyList then historyList:GetChildren() else {}
		for _, row in rows do
			if row:IsA("Frame") and row.Name == "HistoryRow" and row.Visible and row.LayoutOrder < order then
				newest, order = row, row.LayoutOrder
			end
		end
		click(if newest then newest:FindFirstChild("HistoryHeader") else nil)
		return newest ~= nil
	elseif action.kind == "port" then
		workspace:SetAttribute("UmbilicalPort", nil)
		task.wait(0.2)
		local box = find("PortInput")
		if box then
			box:SetAttribute("TestPort", action.port)
		end
		return box ~= nil
	elseif action.kind == "size" then
		local panel = widget()
		return if panel then { panel.AbsoluteSize.X, panel.AbsoluteSize.Y } else nil
	end
	return nil
end

local lastScene = -1
local started = os.clock()
while os.clock() - started < 900 do
	local scene = get(HARNESS .. "/scene")
	if scene and scene.done then
		break
	end
	if scene and scene.id ~= lastScene then
		lastScene = scene.id
		local results = {}
		for _, action in scene.actions do
			table.insert(results, run(action))
		end
		task.wait(scene.settle or 0.4)
		post(HARNESS .. "/ack", { id = scene.id, results = results })
	end
	task.wait(0.1)
end
local panel = widget()
if panel then
	panel:SetAttribute("TestTheme", nil)
end
