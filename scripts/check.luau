--!strict
-- Every check, in order: formatting (StyLua), types (luau-lsp), unit tests, parity with Rojo, serve end to end.
--
--   lune run scripts/check.luau [--fix] [--exe]
--
-- --fix formats instead of checking the format. --exe also builds build/umbilical.exe and runs the parity gate
-- against it.

local process = require("@lune/process")

local FIX = table.find(process.args, "--fix") ~= nil
local EXE = table.find(process.args, "--exe") ~= nil
local CODE = { "src", "scripts", "tests/unit.luau", "tests/parity.luau", "tests/serve.luau", "tests/lib" }

local failed: { string } = {}

local function step(name: string, program: string, args: { string })
	local start = os.clock()
	local result = process.exec(program, args)
	local output = result.stdout .. result.stderr
	-- luau-lsp exits 0 even when it reports type errors.
	local ok = result.ok and not string.find(output, "TypeError", 1, true)
	print(string.format("%s %s (%.0f ms)", if ok then "ok  " else "FAIL", name, (os.clock() - start) * 1000))
	if not ok then
		print(output)
		table.insert(failed, name)
	end
end

local styluaArgs = table.clone(CODE)
if not FIX then
	table.insert(styluaArgs, 1, "--check")
end
step(if FIX then "format" else "format check", "stylua", styluaArgs)

local analyzeArgs = { "analyze", "--platform=standard" }
table.move(CODE, 1, #CODE, #analyzeArgs + 1, analyzeArgs)
step("types", "luau-lsp", analyzeArgs)

step("unit tests", "lune", { "run", "tests/unit.luau" })
step("parity with rojo (lune run)", "lune", { "run", "tests/parity.luau" })
step("serve end to end (lune run)", "lune", { "run", "tests/serve.luau" })
if EXE then
	step("build umbilical.exe", "lune", { "run", "scripts/exe.luau" })
	step(
		"parity with rojo (umbilical.exe)",
		"lune",
		{ "run", "tests/parity.luau", "--exe", "build/umbilical.exe" }
	)
	step(
		"serve end to end (umbilical.exe)",
		"lune",
		{ "run", "tests/serve.luau", "--exe", "build/umbilical.exe" }
	)
end

if #failed > 0 then
	print(`CHECK FAILED: {table.concat(failed, ", ")}`)
	process.exit(1)
end
print("CHECK OK")
