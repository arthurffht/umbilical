--!strict
-- Spike D: file watching by polling modification times (Lune has no native watcher).
-- Usage: lune run spike/watch/watch.luau <root> [seconds] [intervalMs]
-- Scans every .luau/.json file under <root>, reports scan cost, and how fast a file written during the run is seen.

local fs = require("@lune/fs")
local process = require("@lune/process")
local task = require("@lune/task")

local ROOT = process.args[1] or "."
local SECONDS = tonumber(process.args[2]) or 20
local INTERVAL = (tonumber(process.args[3]) or 200) / 1000

local function scan(dir: string, into: { [string]: number })
	for _, name in fs.readDir(dir) do
		local path = dir .. "/" .. name
		if fs.isDir(path) then
			if name ~= ".git" and name ~= "build" and name ~= "node_modules" then
				scan(path, into)
			end
		elseif string.match(name, "%.luau$") or string.match(name, "%.json$") then
			local meta = fs.metadata(path)
			into[path] = if meta.modifiedAt then meta.modifiedAt.unixTimestampMillis else 0
		end
	end
end

local probe = ROOT .. "/.umbilical-watch-probe.luau"
local previous: { [string]: number } = {}
scan(ROOT, previous)
local files = 0
for _ in previous do
	files += 1
end

local scanTimes: { number } = {}
local writtenAt: number? = nil
local seenAfterMs: number? = nil
local started = os.clock()
while os.clock() - started < SECONDS do
	if writtenAt == nil and os.clock() - started > SECONDS / 2 then
		fs.writeFile(probe, "return 1\n")
		writtenAt = os.clock()
	end
	local t = os.clock()
	local current: { [string]: number } = {}
	scan(ROOT, current)
	table.insert(scanTimes, (os.clock() - t) * 1000)
	if writtenAt and not seenAfterMs and current[probe] and not previous[probe] then
		seenAfterMs = (os.clock() - writtenAt) * 1000
	end
	previous = current
	task.wait(INTERVAL)
end
if fs.isFile(probe) then
	fs.removeFile(probe)
end
table.sort(scanTimes)
print(
	string.format(
		"files=%d scans=%d scan median=%.2f ms max=%.2f ms; new file seen after %.0f ms (interval %d ms)",
		files,
		#scanTimes,
		scanTimes[#scanTimes // 2 + 1],
		scanTimes[#scanTimes],
		seenAfterMs or -1,
		INTERVAL * 1000
	)
)
