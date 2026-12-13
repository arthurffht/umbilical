--!strict
-- Stable IDs for project checkouts, stored in the user's Umbilical data folder.

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local pathLib = require("./path")
local platform = require("./platform")

local identity = {}

-- The lock is held for a few milliseconds. One older than this was left by a process killed while holding it:
-- without this, every later start would wait for the lock and fall back to a new, unstored id.
identity.staleLockSeconds = 10

local function newId(): string
	-- Lune 0.11's GetDebugId exposes the rbx_types referent, a random 128-bit value from
	-- Rust's OS-seeded thread RNG. This avoids a subprocess and Luau's math.random seed.
	local instance = roblox.Instance.new("Folder")
	local id = string.lower(instance:GetDebugId())
	instance:Destroy()
	return id
end

local function readProjects(file: string): { [string]: string }
	local projects: { [string]: string } = {}
	if fs.isFile(file) then
		local contents = fs.readFile(file)
		local ok, decoded = pcall(serde.decode, "json" :: "json", contents)
		if ok and type(decoded) == "table" then
			for key, id in decoded do
				if
					type(key) == "string"
					and type(id) == "string"
					and #id == 32
					and id:match("^[0-9a-f]+$")
				then
					projects[key] = id
				end
			end
		end
	end
	return projects
end

local function saveProject(file: string, key: string, id: string): string
	local staging = `{file}.{id}.tmp`
	local lock = `{file}.lock`
	fs.writeDir(staging)
	local locked = false
	local ok, result = pcall(function(): string
		-- A nonempty directory can be renamed into place by only one writer. Re-read under the lock
		-- so simultaneous starts in the same checkout or in different worktrees agree on the registry.
		fs.writeFile(pathLib.join(staging, "owner"), id)
		local deadline = os.clock() + 3
		repeat
			locked = pcall(fs.move, staging, lock, false)
			if not locked then
				local okMeta, meta: any = pcall(fs.metadata, lock)
				if
					okMeta
					and meta.exists
					and meta.modifiedAt
					and os.time() - meta.modifiedAt.unixTimestamp >= identity.staleLockSeconds
				then
					print(`warning: removing a stale lock {lock}`)
					pcall(fs.removeDir, lock)
				else
					task.wait(0.02)
				end
			end
		until locked or os.clock() >= deadline
		if not locked then
			error(`timed out acquiring {lock}`, 0)
		end

		local projects = readProjects(file)
		if projects[key] then
			return projects[key]
		end
		projects[key] = id
		local tmp = pathLib.join(lock, "projects.json.tmp")
		fs.writeFile(tmp, serde.encode("json", projects, true))
		fs.move(tmp, file, true)
		return id
	end)
	-- Move the lock aside while it is still nonempty, then remove its staging files.
	local clean, cleanErr = pcall(function()
		if locked then
			fs.move(lock, staging)
		end
		fs.removeDir(staging)
	end)
	if not clean then
		print(`warning: could not clean up the project identity lock: {cleanErr}`)
	end
	if not ok then
		error(result, 0)
	end
	return result
end

function identity.projectId(projectFilePath: string): string
	local key = pathLib.absolute(projectFilePath)
	if platform.isWindows() then
		key = string.lower(key)
	end
	local override = process.env.UMBILICAL_DATA_DIR
	local folder = if override and override ~= ""
		then pathLib.join(override, "Umbilical")
		else platform.cacheDir()
	local file = pathLib.join(folder, "projects.json")
	local id = newId()
	local ok, result = pcall(function(): string
		return readProjects(file)[key] or saveProject(file, key, id)
	end)
	if ok then
		return result
	end
	print(`warning: could not persist projectId in {file}: {result}`)
	return id
end

return identity
