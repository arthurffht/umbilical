--!strict
-- Spike D2: native file watching through a helper process (spike/watch/native-watch.ps1). Measures how long a
-- written file takes to show up as an event. Usage: lune run spike/watch/native.luau <root> [holdSeconds]

local fs = require("@lune/fs")
local process = require("@lune/process")
local task = require("@lune/task")

local ROOT = process.args[1] or "."
local HOLD = tonumber(process.args[2]) or 6
local helper = string.gsub(process.cwd, "[/\\]$", "") .. "\\spike\\watch\\native-watch.ps1"

local exe = process.args[3]
local child = if exe
	then process.create(exe, { ROOT })
	else process.create(
		"powershell",
		{ "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", helper, "-Root", ROOT }
	)
local buffer = ""
local function waitFor(pattern: string, timeout: number): boolean
	local started = os.clock()
	while os.clock() - started < timeout do
		local chunk = child.stdout:read()
		if chunk == nil then
			return false
		end
		buffer ..= chunk
		if string.find(buffer, pattern, 1, true) then
			return true
		end
	end
	return false
end

local readyStart = os.clock()
assert(waitFor("ready", 20), "watcher did not start")
print(string.format("watcher ready after %.0f ms", (os.clock() - readyStart) * 1000))
task.wait(HOLD) -- idle period: measure CPU/RAM from outside
local probe = ROOT .. "/umbilical-native-probe.luau"
local written = os.clock()
fs.writeFile(probe, "return 1\n")
local seen = waitFor("umbilical-native-probe.luau", 10)
print(string.format("new file event: %s after %.1f ms", tostring(seen), (os.clock() - written) * 1000))
fs.removeFile(probe)
child:kill()
