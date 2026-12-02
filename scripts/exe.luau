--!strict
-- Builds `build/umbilical[.exe]`: darklua bundles src/ into one file (`lune build` does not follow `require`), then
-- `lune build` compiles it into a standalone executable.
--
--   lune run scripts/exe.luau [--out <file>]

local fs = require("@lune/fs")
local process = require("@lune/process")

local platform = require("../src/lib/platform")

local outIndex = table.find(process.args, "--out")
local OUT = if outIndex then process.args[outIndex + 1] else "build/umbilical" .. platform.exeSuffix()
local BUNDLE = "build/bundle/umbilical.luau"

local function run(program: string, args: { string })
	local result = process.exec(program, args)
	if not result.ok then
		print(`{program} failed:\n{result.stdout}{result.stderr}`)
		process.exit(1)
	end
end

if not fs.isDir("build/bundle") then
	fs.writeDir("build/bundle")
end
-- The Studio plugin and native helper are embedded in src/generated/ before bundling.
run("lune", { "run", "scripts/plugin.luau" })
run("lune", { "run", "scripts/native.luau" })
local start = os.clock()
run("darklua", { "process", "src/main.luau", BUNDLE, "--config", ".darklua.json" })
local bundled = os.clock()
run("lune", { "build", BUNDLE, "-o", OUT })
-- `lune build` appends bytecode + `cr3sc3nt` magic after Mach-O `__LINKEDIT`, so `codesign` rejects strict
-- validation (and rewriting the tail would break `cr3sc3nt`). Apple Silicon executes the linker-signed base
-- binary directly; verify immediately that the produced binary launches cleanly.
run(OUT, { "version" })
print(
	string.format(
		"built %s: %d bytes (bundle %d bytes, darklua %.0f ms, lune build %.0f ms)",
		OUT,
		#fs.readFile(OUT),
		#fs.readFile(BUNDLE),
		(bundled - start) * 1000,
		(os.clock() - bundled) * 1000
	)
)
