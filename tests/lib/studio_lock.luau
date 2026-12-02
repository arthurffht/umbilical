--!strict
-- A machine-wide lock for tests that drive Roblox Studio. Several checkouts (worktrees) may run their Studio tests at
-- the same time, but they share Studio's plugin folder and settings: only one may run at once. The lock is a file in
-- the user's local data folder holding a token and the time it was taken; a lock older than STALE seconds is
-- considered abandoned (a test that crashed without releasing it).

local fs = require("@lune/fs")
local task = require("@lune/task")

local pathLib = require("../../src/lib/path")
local platform = require("../../src/lib/platform")

local studioLock = {}

local STALE = 20 * 60

local function lockPath(): string
	local folder = platform.cacheDir()
	if not fs.isDir(folder) then
		fs.writeDir(folder)
	end
	return pathLib.join(folder, "studio-test.lock")
end

local function read(path: string): (string?, number?)
	local ok, contents = pcall(fs.readFile, path)
	if not ok then
		return nil, nil
	end
	local token, taken = string.match(contents, "^(%S+) (%d+)")
	return token, tonumber(taken)
end

-- Waits until no other Studio test holds the lock, takes it and returns a function that releases it.
function studioLock.acquire(label: string): () -> ()
	local path = lockPath()
	local token = string.format("%s-%d-%d", label, os.time(), math.random(1, 1e9))
	local announced = false
	while true do
		local holder, taken = read(path)
		if holder == nil or taken == nil or os.time() - taken > STALE then
			fs.writeFile(path, `{token} {os.time()}`)
			task.wait(0.2)
			if read(path) == token then
				break
			end
		elseif not announced then
			print(`waiting for another Studio test to finish ({holder})`)
			announced = true
		end
		task.wait(2)
	end
	return function()
		if read(path) == token then
			pcall(fs.removeFile, path)
		end
	end
end

return studioLock
