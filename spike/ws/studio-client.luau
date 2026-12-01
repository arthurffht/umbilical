-- Spike A, Studio side: run by Studio's official CLI (`--task RunScript`, command bar permissions). Connects to the
-- Lune server over a WebSocket (HttpService:CreateWebStreamClient, Studio only), answers pings, applies a script
-- patch and reports how long it took, then waits for the server to say bye.
local HttpService = game:GetService("HttpService")
local PORT = 34901
local started = os.clock()
local done = false

local function log(text: string)
	print(string.format("[UMB %5.2fs] %s", os.clock() - started, text))
end

pcall(function()
	HttpService.HttpEnabled = true
end)

local ok, client = pcall(function()
	return HttpService:CreateWebStreamClient(Enum.WebStreamClientType.WebSocket, {
		Url = "ws://127.0.0.1:" .. PORT,
	})
end)
if not ok then
	log("create failed: " .. tostring(client))
	return
end
log("client created")

local received = 0
client.Opened:Connect(function(status)
	log("opened " .. tostring(status))
	client:Send(HttpService:JSONEncode({ op = "hello" }))
	log("hello sent")
end)
client.Error:Connect(function(status, message)
	log("error " .. tostring(status) .. " " .. tostring(message))
	done = true
end)
client.Closed:Connect(function()
	log("closed")
	done = true
end)
client.MessageReceived:Connect(function(message)
	received += 1
	if received <= 3 then
		log("recv " .. string.sub(tostring(message), 1, 120))
	end
	local m = HttpService:JSONDecode(message)
	if m.op == "ping" then
		client:Send(HttpService:JSONEncode({ op = "pong", i = m.i }))
	elseif m.op == "patch" then
		local applyStart = os.clock()
		local folder = Instance.new("Folder")
		folder.Name = "UmbilicalSpike"
		folder.Parent = game:GetService("ServerStorage")
		local module = Instance.new("ModuleScript")
		module.Name = m.name
		module.Source = m.source
		module.Parent = folder
		local applyMs = (os.clock() - applyStart) * 1000
		local okRequire, value = pcall(require, module)
		client:Send(HttpService:JSONEncode({
			op = "patched",
			applyMs = applyMs,
			length = #module.Source,
			required = if okRequire then value else tostring(value),
		}))
		log(string.format("patch applied in %.2f ms (%d bytes)", applyMs, #module.Source))
	elseif m.op == "bye" then
		log("bye")
		client:Close()
	end
end)

while not done and os.clock() - started < 60 do
	task.wait(0.05)
end
log("finished, done=" .. tostring(done))
