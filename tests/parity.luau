--!strict
-- Parity gate against Rojo: builds every case with `rojo` and with Umbilical and requires the same bytes (binary
-- places and models, sourcemaps) or the same instance tree (XML files, whose referents are random).
--
--   lune run tests/parity.luau [--subframe <folder>] [--exe <umbilical.exe>]
--
-- Subframe defaults to ../subframe and is skipped when absent. With --exe the compiled executable is tested
-- instead of `lune run src/main.luau`.

local fs = require("@lune/fs")
local process = require("@lune/process")

local chunks = require("./lib/chunks")
local compare = require("./lib/compare")

local function option(name: string): string?
	local index = table.find(process.args, name)
	return if index then process.args[index + 1] else nil
end

local OUT = "build/parity"
local subframe = option("--subframe") or "../subframe"
local exe = option("--exe")

type Case = { name: string, project: string, outputs: { string } }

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

local SOURCEMAP_MODES = {
	{ label = "scripts", flags = {} },
	{ label = "all", flags = { "--include-non-scripts" } },
	{ label = "absolute", flags = { "--include-non-scripts", "--absolute" } },
}

local failures = 0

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
	print(`{if ok then "ok  " else "FAIL"} {line}`)
	if not ok then
		failures += 1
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
			local diffs, count = compare.files(rojoBytes, ownBytes, rojoFile)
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
end

if failures > 0 then
	print(`PARITY FAILED: {failures} check(s)`)
	process.exit(1)
end
print("PARITY OK")
