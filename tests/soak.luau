--!strict
-- Soak test: random file churn against `umbilical serve` for a long time. Every round churns files for a while,
-- lets the server catch up, and then requires that it still answers, reports no error, and that the mirrored tree
-- equals a fresh snapshot of the project. Roadmap phase 6 gate: one hour with zero crashes on every OS
-- (.github/workflows/soak.yml).
--
--   lune run tests/soak.luau [--minutes 60] [--round 30] [--seed <n>] [--exe <umbilical>]

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local task = require("@lune/task")

local pathLib = require("../src/lib/path")
local serveclient = require("./lib/serveclient")

local function argValue(name: string): string?
	local index = table.find(process.args, name)
	return if index then process.args[index + 1] else nil
end

local MINUTES = tonumber(argValue("--minutes")) or 60
local ROUND_SECONDS = tonumber(argValue("--round")) or 30
local SEED = tonumber(argValue("--seed")) or os.time()
local EXE = argValue("--exe")
local WORK = pathLib.absolute("build/soak-test")

local seed = SEED
local function random(n: number): number
	seed = (seed * 1103515245 + 12345) % 2147483648
	return seed // 65536 % n + 1
end

local function pick<T>(list: { T }): T
	return list[random(#list)]
end

local function writeFile(filePath: string, contents: string)
	local parent = pathLib.parent(filePath)
	if not fs.isDir(parent) then
		fs.writeDir(parent)
	end
	fs.writeFile(filePath, contents)
end

if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
local projFile = `{WORK}/default.project.json`
writeFile(
	projFile,
	[[{
	"name": "Soak",
	"tree": {
		"$className": "DataModel",
		"ReplicatedStorage": {
			"$className": "ReplicatedStorage",
			"Src": { "$path": "src" },
			"Inner": { "$path": "inner/inner.project.json" }
		},
		"Workspace": {
			"$className": "Workspace",
			"Models": { "$path": "models" }
		}
	}
}]]
)
local INNER_PROJECT = '{"name":"Inner","tree":{"$className":"Folder","Lib":{"$path":"lib"}}}'
writeFile(`{WORK}/src/Keep.luau`, "return 'keep'\n")
writeFile(`{WORK}/inner/inner.project.json`, INNER_PROJECT)
writeFile(`{WORK}/inner/lib/Init.luau`, "return 'lib'\n")
writeFile(`{WORK}/models/.gitkeep`, "")

local NAMES = { "Alpha", "Beta", "Gamma", "Delta", "Epsilon", "alpha" }
local FOLDERS = { `{WORK}/src`, `{WORK}/src/Shared`, `{WORK}/src/Shared/Deep`, `{WORK}/inner/lib` }

local function modelBytes(step: number): string
	local model = roblox.Instance.new("Model")
	model.Name = "Generated"
	for i = 1, 1 + step % 20 do
		local part = roblox.Instance.new("Part")
		part.Name = `Part{i}`
		(part :: any).Anchored = step % 2 == 0
		part.Parent = model
	end
	return roblox.serializeModel({ model })
end

-- One random change. Failures (a folder removed in the meantime, a move onto an existing name) are part of the
-- churn and are ignored.
local function churnOnce(step: number)
	local folder = pick(FOLDERS)
	local name = pick(NAMES)
	local target = `{folder}/{name}`
	local action = random(12)
	pcall(function()
		if action == 1 then
			writeFile(`{target}.luau`, `return {step}\n`)
		elseif action == 2 then
			writeFile(`{target}/Sub{random(3)}/Mod{random(4)}.luau`, `return {step}\n`)
		elseif action == 3 then
			fs.removeFile(`{target}.luau`)
		elseif action == 4 then
			fs.removeDir(target)
		elseif action == 5 then
			fs.move(target, `{folder}/{pick(NAMES)}Moved`)
		elseif action == 6 then
			writeFile(`{target}/init.meta.json`, `\{"attributes":\{"Step":{step}}}`)
		elseif action == 7 then
			writeFile(`{target}.model.json`, `\{"className":"Configuration","attributes":\{"Step":{step}}}`)
		elseif action == 8 then
			-- Not `{target}.json`: two ModuleScripts with one name would make the comparison ambiguous.
			writeFile(`{target}Data.json`, `\{"step":{step},"list":[1,2,3]}`)
		elseif action == 9 then
			writeFile(`{WORK}/models/{name}.rbxm`, modelBytes(step))
		elseif action == 10 then
			fs.removeFile(`{WORK}/models/{name}.rbxm`)
		elseif action == 11 then
			-- The nested project vanishes for a moment, then comes back.
			if fs.isFile(`{WORK}/inner/inner.project.json`) then
				fs.removeFile(`{WORK}/inner/inner.project.json`)
			else
				writeFile(`{WORK}/inner/inner.project.json`, INNER_PROJECT)
			end
		else
			writeFile(`{target}.txt`, string.rep(`line {step}\n`, random(50)))
		end
	end)
end

print(`soak: {MINUTES} min, rounds of {ROUND_SECONDS} s, seed {SEED}{if EXE then ", " .. EXE else ""}`)
local srv = serveclient.start(projFile, { exe = EXE, salt = WORK, client = "tests/soak.luau" })
local deadline = os.clock() + MINUTES * 60
local steps = 0
local rounds = 0
local failures = 0
local slowestCatchUp = 0
while os.clock() < deadline do
	rounds += 1
	local roundEnd = math.min(deadline, os.clock() + ROUND_SECONDS)
	local roundSteps = 0
	while os.clock() < roundEnd do
		steps += 1
		roundSteps += 1
		churnOnce(steps)
		task.wait(0.005 * random(4))
	end
	-- Leave the project valid (the nested project file back in place), then let the server catch up.
	writeFile(`{WORK}/inner/inner.project.json`, INNER_PROJECT)
	local catchUpStart = os.clock()
	local patches = srv.settle(2, 120)
	local catchUp = os.clock() - catchUpStart - 2
	slowestCatchUp = math.max(slowestCatchUp, catchUp)
	local status = srv.status()
	local synced, diff = serveclient.inSync(srv.client, projFile)
	local ok = status ~= nil and status.lastError == nil and synced
	print(
		`{if ok then "ok  " else "FAIL"} round {rounds}: {roundSteps} changes, {patches} patches, caught up in {string.format(
			"%.2f",
			math.max(catchUp, 0)
		)} s{if ok
			then ""
			else `: alive={status ~= nil}, lastError={if status then tostring(status.lastError) else "?"}, {diff or "in sync"}`}`
	)
	if not ok then
		failures += 1
		if status == nil then
			break -- the server is gone; nothing more to learn
		end
	end
end
srv.stop()

print(
	`soak: {steps} changes in {rounds} rounds, slowest catch-up {string.format("%.2f", slowestCatchUp)} s, {failures} failure(s), seed {SEED}`
)
if failures > 0 then
	print("SOAK FAILED")
	process.exit(1)
end
print("SOAK OK")
process.exit(0)
