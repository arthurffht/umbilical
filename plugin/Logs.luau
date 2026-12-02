--!strict
-- Streams Roblox Studio Output (LogService.MessageOut) to `umbilical serve` in small batches.

local LogService = game:GetService("LogService")

local Utf8 = require(script.Parent.Utf8)

local Logs = {}

export type Entry = {
	time: number,
	level: string,
	message: string,
}

local FLUSH_INTERVAL = 0.1
local MAX_BATCH = 50
local MAX_BATCH_BYTES = 128 * 1024
local MAX_MESSAGE_LENGTH = 16384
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
local runId = 0
local connection: RBXScriptConnection? = nil

local function nowTimestamp(): number
	local ok, dt = pcall(DateTime.now)
	if ok and dt then
		return dt.UnixTimestampMillis / 1000
	end
	return os.time()
end

function Logs.start(onFlush: (entries: { Entry }) -> boolean)
	if running then
		return
	end
	running = true
	runId += 1
	local myRun = runId
	connection = LogService.MessageOut:Connect(function(message: string, messageType: Enum.MessageType)
		local sanitized = Utf8.sanitize(message)
		local clipped = if #sanitized > MAX_MESSAGE_LENGTH
			then string.sub(sanitized, 1, MAX_MESSAGE_LENGTH) .. "\n... (truncated)"
			else sanitized
		local entry: Entry = {
			time = nowTimestamp(),
			level = LEVEL[messageType] or "output",
			message = clipped,
		}
		table.insert(buffer, entry)
		if #buffer > MAX_QUEUED then
			table.remove(buffer, 1)
		end
	end)
	task.spawn(function()
		while running and myRun == runId do
			task.wait(FLUSH_INTERVAL)
			if not running or myRun ~= runId then
				break
			end
			if #buffer > 0 then
				local batch: { Entry } = {}
				local totalBytes = 0
				local limit = math.min(#buffer, MAX_BATCH)
				for i = 1, limit do
					local entry = buffer[i]
					local entryBytes = #entry.message + 48
					if i > 1 and totalBytes + entryBytes > MAX_BATCH_BYTES then
						break
					end
					table.insert(batch, entry)
					totalBytes += entryBytes
				end
				if #batch > 0 and onFlush(batch) then
					local rest: { Entry } = {}
					table.move(buffer, #batch + 1, #buffer, 1, rest)
					buffer = rest
					streamed += #batch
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
	runId += 1
	if connection then
		connection:Disconnect()
		connection = nil
	end
	buffer = {}
end

return Logs
