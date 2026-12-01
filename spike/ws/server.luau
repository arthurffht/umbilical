--!strict
-- Spike A, server side: a Lune WebSocket server that Studio connects to. Logs every frame both ways, measures ping
-- round trips and how long a large script patch takes to be applied in Studio, then writes the results as JSON.
-- Usage: lune run spike/ws/server.luau [port] [out.json]

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local PORT = tonumber(process.args[1]) or 34901
local OUT = process.args[2] or "build/ws-result.json"
local TIMEOUT = 90

local result: { [string]: any } = { connected = false, frames = {} }
local finished = false
local started = os.clock()

local function note(text: string)
	local line = string.format("%6.2fs %s", os.clock() - started, text)
	table.insert(result.frames, line)
	print(line)
end

local function session(ws: any)
	result.connected = true
	note("websocket open")
	-- Studio speaks first (hello) in this protocol; then the server drives.
	local hello = ws:next()
	note("recv " .. tostring(hello))
	local rtts: { number } = {}
	for i = 1, 50 do
		local sent = os.clock()
		ws:send(serde.encode("json", { op = "ping", i = i }))
		local reply = ws:next()
		if i <= 3 or reply == nil then
			note(`ping {i} -> {tostring(reply)}`)
		end
		if reply == nil then
			break
		end
		table.insert(rtts, (os.clock() - sent) * 1000)
	end
	table.sort(rtts)
	result.pings = #rtts
	result.rttMedianMs = rtts[math.max(1, #rtts // 2)]
	result.rttMaxMs = rtts[#rtts]

	local source = "return 42\n" .. string.rep("-- padding line for a large module, about 36 bytes\n", 3000)
	local sent = os.clock()
	ws:send(serde.encode("json", { op = "patch", name = "Spike", source = source }))
	local ack = ws:next()
	note("patch ack " .. string.sub(tostring(ack), 1, 200))
	result.patchRoundTripMs = (os.clock() - sent) * 1000
	result.patchBytes = #source
	result.patchAck = if ack then serde.decode("json", ack) else nil
	ws:send(serde.encode("json", { op = "bye" }))
	task.wait(0.5)
	ws:close()
end

local handle = net.serve(PORT, {
	address = "http://127.0.0.1",
	handleRequest = function(request)
		note(`http {request.method} {request.path}`)
		return { status = 200, body = "umbilical spike" }
	end,
	handleWebSocket = function(ws)
		local ok, err = pcall(session, ws)
		if not ok then
			note("session error: " .. tostring(err))
		end
		result.closeCode = ws.closeCode
		finished = true
	end,
})
note(`listening on 127.0.0.1:{PORT}`)

while not finished and os.clock() - started < TIMEOUT do
	task.wait(0.1)
end
handle:stop()
result.finished = finished
fs.writeFile(OUT, serde.encode("json", result, true))
process.exit(if finished then 0 else 1)
