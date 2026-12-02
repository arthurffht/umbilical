--!strict
-- Parity gate against Rojo: builds every case with `rojo` and with Umbilical and requires the same bytes (binary
-- places and models, sourcemaps) or the same instance tree (XML files, whose referents are random).
--
--   lune run tests/parity.luau [--subframe <folder>] [--exe <umbilical.exe>] [--only <text>] [--strict] [--corpus]
--
-- Subframe defaults to ../subframe and is skipped when absent. With --exe the compiled executable is tested
-- instead of `lune run src/main.luau`. The cases also include every project of Rojo 7.7.1's own build tests
-- (rojo-test/build-tests, cloned into build/rojo-src on first use); the ones Umbilical does not handle yet are in
-- `PENDING` and are reported as "todo" without failing the gate, unless --strict. With --corpus the 8 open-source
-- Rojo projects in tests/corpus.json are also fetched into build/corpus/ and compared (cases that still differ are
-- listed in `CORPUS_PENDING`). --only keeps the cases whose name contains the text.

local fs = require("@lune/fs")
local process = require("@lune/process")

local jsonc = require("../src/lib/jsonc")
local chunks = require("./lib/chunks")
local compare = require("./lib/compare")
local corpus = require("./lib/corpus")

local function option(name: string): string?
	local index = table.find(process.args, name)
	return if index then process.args[index + 1] else nil
end

local OUT = "build/parity"
local subframe = option("--subframe") or "../subframe"
local exe = option("--exe")
local only = option("--only")
local strict = table.find(process.args, "--strict") ~= nil
local useCorpus = table.find(process.args, "--corpus") ~= nil

local ROJO_REV = "v7.7.1"
local ROJO_SRC = "build/rojo-src"
local BUILD_TESTS = `{ROJO_SRC}/rojo-test/build-tests`

-- Rojo build tests that Umbilical does not pass yet (phase 4 empties this list).
local PENDING: { [string]: boolean } = {}

-- Corpus projects (tests/corpus.json) that Umbilical does not pass yet.
local CORPUS_PENDING: { [string]: boolean } = {
	-- .rbxlx deserialize fails on U+0010 control character in a script (.rbxl and sourcemaps pass)
	vesteria = true,
	-- .json files are not supported by Umbilical yet
	["rbx-util"] = true,
	-- Rbxmx files are not supported by Umbilical yet
	["vmf-importer-plugin"] = true,
	-- nested project tree is empty (node_modules.project.json)
	nevermore = true,
	-- Rbxmx files are not supported by Umbilical yet
	adonis = true,
	-- Toml files are not supported by Umbilical yet
	["rbx-bufferize"] = true,
	-- .model.json files are not supported by Umbilical yet
	["roblox-gear"] = true,
}

type Case = { name: string, project: string, outputs: { string }, pending: boolean? }

local cases: { Case } = {
	{
		name = "fixture-place",
		project = "tests/fixtures/full/default.project.json",
		outputs = { "rbxl", "rbxlx" },
	},
	{
		name = "fixture-model",
		project = "tests/fixtures/full/model.project.json",
		outputs = { "rbxm", "rbxmx" },
	},
	{
		name = "fixture-syncrules",
		project = "tests/fixtures/syncrules/default.project.json",
		outputs = { "rbxm", "rbxmx" },
	},
	{
		name = "fixture-data",
		project = "tests/fixtures/data/default.project.json",
		outputs = { "rbxm", "rbxmx" },
	},
	{
		name = "fixture-values",
		project = "tests/fixtures/values/default.project.json",
		outputs = { "rbxm", "rbxmx" },
	},
	{
		name = "fixture-models",
		project = "tests/fixtures/models/default.project.json",
		outputs = { "rbxm", "rbxmx" },
	},
}
if fs.isFile(subframe .. "/default.project.json") then
	table.insert(
		cases,
		{ name = "subframe-place", project = subframe .. "/default.project.json", outputs = { "rbxl" } }
	)
	table.insert(
		cases,
		{ name = "subframe-model", project = subframe .. "/model.project.json", outputs = { "rbxm" } }
	)
else
	print(`skipped Subframe: {subframe}/default.project.json not found`)
end

if not fs.isDir(BUILD_TESTS) then
	local result = process.exec("git", {
		"clone",
		"--quiet",
		"--depth",
		"1",
		"--branch",
		ROJO_REV,
		"https://github.com/rojo-rbx/rojo",
		ROJO_SRC,
	})
	if not result.ok then
		print(`cannot clone Rojo {ROJO_REV} into {ROJO_SRC}: {result.stderr}`)
		process.exit(1)
	end
end
local buildTests = fs.readDir(BUILD_TESTS)
table.sort(buildTests)
for _, testName in buildTests do
	local project = `{BUILD_TESTS}/{testName}/default.project.json`
	if not fs.isFile(project) then
		continue
	end
	local ok, raw = pcall(jsonc.readFile, project)
	local isPlace = ok
		and type(raw) == "table"
		and type(raw.tree) == "table"
		and raw.tree["$className"] == "DataModel"
	table.insert(cases, {
		name = `rojo-{testName}`,
		project = project,
		outputs = if isPlace then { "rbxl" } else { "rbxm", "rbxmx" },
		pending = PENDING[testName],
	})
end

if useCorpus then
	for _, entry in corpus.load() do
		local name = `corpus-{entry.name}`
		if only and not string.find(name, only, 1, true) then
			continue
		end
		local project = corpus.ensure(entry)
		table.insert(cases, {
			name = name,
			project = project,
			outputs = { entry.output, entry.output .. "x" },
			pending = CORPUS_PENDING[entry.name],
		})
	end
end

if only then
	local kept: { Case } = {}
	for _, case in cases do
		if string.find(case.name, only, 1, true) then
			table.insert(kept, case)
		end
	end
	cases = kept
end

local SOURCEMAP_MODES = {
	{ label = "scripts", flags = {} },
	{ label = "all", flags = { "--include-non-scripts" } },
	{ label = "absolute", flags = { "--include-non-scripts", "--absolute" } },
}

local failures = 0
local pendingFailures = 0
local passingPending: { string } = {}
local currentPending = false
local currentFailed = false

local function run(program: string, args: { string }): (boolean, string, number)
	local start = os.clock()
	local result = process.exec(program, args)
	return result.ok, result.stdout .. result.stderr, (os.clock() - start) * 1000
end

local function umbilical(args: { string }): (boolean, string, number)
	if exe then
		return run(exe, args)
	end
	local full = { "run", "src/main.luau" }
	table.move(args, 1, #args, #full + 1, full)
	return run("lune", full)
end

local function report(ok: boolean, line: string, details: { string }?)
	if not ok and currentPending and not strict then
		print(`todo {line}`)
		pendingFailures += 1
		currentFailed = true
		return
	end
	print(`{if ok then "ok  " else "FAIL"} {line}`)
	if not ok then
		failures += 1
		currentFailed = true
		local list: { string } = details or {}
		for i, detail in list do
			if i > 20 then
				print(`       ... {#list - 20} more`)
				break
			end
			print(`       {detail}`)
		end
	end
end

if fs.isDir(OUT) then
	fs.removeDir(OUT)
end
fs.writeDir(OUT)

for _, case in cases do
	currentPending = case.pending == true
	currentFailed = false
	for _, extension in case.outputs do
		local rojoFile = `{OUT}/{case.name}.rojo.{extension}`
		local ownFile = `{OUT}/{case.name}.umbilical.{extension}`
		local rojoOk, rojoOut, rojoMs = run("rojo", { "build", case.project, "-o", rojoFile })
		local ownOk, ownOut, ownMs = umbilical({ "build", case.project, "-o", ownFile })
		local line = `{case.name} .{extension}`
		if not rojoOk then
			report(false, line, { "rojo failed: " .. rojoOut })
			continue
		elseif not ownOk then
			report(false, line, { "umbilical failed: " .. ownOut })
			continue
		end
		local rojoBytes = fs.readFile(rojoFile)
		local ownBytes = fs.readFile(ownFile)
		local timing = string.format("(rojo %.0f ms, umbilical %.0f ms)", rojoMs, ownMs)
		local isXml = string.sub(extension, -1) == "x"
		if not isXml and rojoBytes == ownBytes then
			report(true, `{line}: same bytes, {#ownBytes} bytes {timing}`)
		else
			local ok, diffsOrErr, count = pcall(compare.files, rojoBytes, ownBytes, rojoFile)
			if not ok then
				report(false, line, { `compare failed: {tostring(diffsOrErr)}` })
				continue
			end
			local diffs = diffsOrErr :: { string }
			if not isXml and #diffs == 0 then
				diffs = { "same instances but different bytes:" }
				for _, chunk in chunks.diff(rojoBytes, ownBytes) do
					table.insert(diffs, chunk)
				end
			end
			report(#diffs == 0, `{line}: same instance tree, {count} instances {timing}`, diffs)
		end
	end

	for _, mode in SOURCEMAP_MODES do
		local rojoFile = `{OUT}/{case.name}.rojo.{mode.label}.json`
		local ownFile = `{OUT}/{case.name}.umbilical.{mode.label}.json`
		local rojoArgs = { "sourcemap", case.project, "-o", rojoFile }
		local ownArgs = { "sourcemap", case.project, "-o", ownFile }
		table.move(mode.flags, 1, #mode.flags, #rojoArgs + 1, rojoArgs)
		table.move(mode.flags, 1, #mode.flags, #ownArgs + 1, ownArgs)
		local rojoOk, rojoOut = run("rojo", rojoArgs)
		local ownOk, ownOut = umbilical(ownArgs)
		local line = `{case.name} sourcemap ({mode.label})`
		if not (rojoOk and ownOk) then
			report(false, line, { "rojo: " .. rojoOut, "umbilical: " .. ownOut })
			continue
		end
		local rojoText = fs.readFile(rojoFile)
		local ownText = fs.readFile(ownFile)
		local details: { string } = {}
		if rojoText ~= ownText then
			for i = 1, math.max(#rojoText, #ownText) do
				if string.sub(rojoText, i, i) ~= string.sub(ownText, i, i) then
					table.insert(details, `first difference at byte {i}:`)
					table.insert(details, "rojo:      " .. string.sub(rojoText, math.max(1, i - 60), i + 60))
					table.insert(details, "umbilical: " .. string.sub(ownText, math.max(1, i - 60), i + 60))
					break
				end
			end
		end
		report(#details == 0, `{line}: same bytes, {#ownText} bytes`, details)
	end
	if currentPending and not currentFailed then
		table.insert(passingPending, case.name)
	end
end

if pendingFailures > 0 then
	print(`todo: {pendingFailures} check(s) of pending cases still differ`)
end
if #passingPending > 0 then
	print(
		`pending cases that now pass (remove them from PENDING/CORPUS_PENDING): {table.concat(
			passingPending,
			", "
		)}`
	)
end
if failures > 0 then
	print(`PARITY FAILED: {failures} check(s)`)
	process.exit(1)
end
print("PARITY OK")
