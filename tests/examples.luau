--!strict
-- Keeps examples/first-fix working, without Studio or network: it builds, `locate` finds the module the walkthrough
-- names, its spec fails as shipped (the exercise is still there) and passes with the one-line fix.
--
--   lune run tests/examples.luau

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")

local pathLib = require("../src/lib/path")
local platform = require("../src/lib/platform")

local EXAMPLE = "examples/first-fix"
local SCORE = "src/shared/Score.luau"
local BUG = "return (streak - 1) // 3"
local FIX = "return streak // 3"
local MARK = "SPEC "

local WORK = pathLib.join(
	platform.tempDir(),
	`umbilical-examples-{os.time()}-{math.floor((os.clock() % 1000) * 1000)}`
)
local COPY = pathLib.join(WORK, "first-fix")

local function umbilical(args: { string }): string
	local result = process.exec("lune", { "run", "src/main.luau", table.unpack(args) })
	assert(result.ok, `umbilical {args[1]} failed: {result.stdout}{result.stderr}`)
	return result.stdout
end

-- Runs the copy's spec in its own Lune process, so nothing stays cached between the two runs.
local function runSpec(): { passed: number, failed: number, failures: { string } }
	local runner = pathLib.join(WORK, "run-spec.luau")
	fs.writeFile(
		runner,
		'local serde = require("@lune/serde")\n'
			.. 'local result = require("./first-fix/src/shared/Score.spec")\n'
			.. `print("{MARK}" .. serde.encode("json", result))\n`
	)
	local result = process.exec("lune", { "run", runner })
	assert(result.ok, `the spec did not run: {result.stdout}{result.stderr}`)
	local json = string.match(result.stdout, `{MARK}([^\r\n]+)`)
	assert(json, `the spec returned nothing: {result.stdout}{result.stderr}`)
	return serde.decode("json", json)
end

local function run(): string
	fs.writeDir(WORK)
	-- Only the sources: a `serve` of the example leaves a sourcemap.json behind.
	fs.writeDir(COPY)
	fs.copy(`{EXAMPLE}/default.project.json`, pathLib.join(COPY, "default.project.json"))
	fs.copy(`{EXAMPLE}/src`, pathLib.join(COPY, "src"))

	local place = pathLib.join(WORK, "FirstFix.rbxl")
	umbilical({ "build", EXAMPLE, "-o", place })
	assert(fs.isFile(place), "build wrote no place")

	local found = serde.decode(
		"json",
		umbilical({ "locate", EXAMPLE, "--instance", "ReplicatedStorage.Shared.Score", "--json" })
	)
	assert(found.count == 1, `locate: {found.count} matches, expected 1`)
	local paths = table.concat(found.matches[1].filePaths, ", ")
	assert(paths == SCORE, `locate: got {paths}, expected {SCORE}`)

	local shipped = runSpec()
	assert(shipped.failed > 0, "the spec passes as shipped: the example has no bug left to fix")
	assert(
		table.find(shipped.failures, "streakBonus(3): expected 1, got 0"),
		`unexpected failures: {table.concat(shipped.failures, "; ")}`
	)

	local scorePath = pathLib.join(COPY, SCORE)
	local source = fs.readFile(scorePath)
	local first, last = string.find(source, BUG, 1, true)
	assert(first and last, `{SCORE} no longer has the line to fix`)
	fs.writeFile(scorePath, string.sub(source, 1, first - 1) .. FIX .. string.sub(source, last + 1))

	local fixed = runSpec()
	assert(fixed.failed == 0, `the fixed spec still fails: {table.concat(fixed.failures, "; ")}`)
	assert(fixed.passed == shipped.passed + shipped.failed, "the two runs made different numbers of checks")
	return `EXAMPLES OK (shipped: {shipped.failed} failed, fixed: {fixed.passed} passed)`
end

local ok, result = pcall(run)
if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
if not ok then
	print(`EXAMPLES FAILED: {result}`)
	process.exit(1)
end
print(result)
process.exit(0)
