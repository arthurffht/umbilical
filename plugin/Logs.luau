--!strict
-- Streams Roblox Studio Output (LogService.MessageOut) to `umbilical serve` in small batches.

local LogService = game:GetService("LogService")

local Logs = {}

export type Entry = {
	time: number,
	level: string,
	message: string,
}

local FLUSH_INTERVAL = 0.1
local MAX_BATCH = 50
local MAX_QUEUED = 500

local LEVEL: { [Enum.MessageType]: string } = {
	[Enum.MessageType.MessageOutput] = "output",
	[Enum.MessageType.MessageInfo] = "info",
	[Enum.MessageType.MessageWarning] = "warning",
	[Enum.MessageType.MessageError] = "error",
}

local buffer: { Entry } = {}
local streamed = 0
local running = false
local connection: RBXScriptConnection? = nil

function Logs.start(onFlush: (entries: { Entry }) -> boolean)
	if running then
		return
	end
	running = true
	connection = LogService.MessageOut:Connect(function(message: string, messageType: Enum.MessageType)
		local entry: Entry = {
			time = os.time(),
			level = LEVEL[messageType] or "output",
			message = message,
		}
		table.insert(buffer, entry)
		if #buffer > MAX_QUEUED then
			table.remove(buffer, 1)
		end
	end)
	task.spawn(function()
		while running do
			task.wait(FLUSH_INTERVAL)
			if #buffer > 0 then
				local count = math.min(#buffer, MAX_BATCH)
				local batch: { Entry } = {}
				for i = 1, count do
					batch[i] = buffer[i]
				end
				if onFlush(batch) then
					local rest: { Entry } = {}
					table.move(buffer, count + 1, #buffer, 1, rest)
					buffer = rest
					streamed += count
				end
			end
		end
	end)
end

function Logs.count(): number
	return streamed
end

function Logs.stop()
	running = false
	if connection then
		connection:Disconnect()
		connection = nil
	end
	buffer = {}
end

return Logs
