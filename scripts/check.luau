--!strict
-- Every check, in order: plugin build, formatting (StyLua), types (luau-lsp; the plugin against Roblox's type
-- definitions, like the examples), unit tests, the examples, parity with Rojo, serve end to end.
--
--   lune run scripts/check.luau [--fix] [--exe] [--studio] [--corpus]
--
-- --fix formats instead of checking the format. --exe also builds build/umbilical.exe and runs the parity and serve
-- tests against it. --studio also runs the plugin in a hidden Roblox Studio (tests/studio.luau, about 25 s).
-- --corpus also passes --corpus to tests/parity.luau to test the open-source projects in tests/corpus.json.

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local platform = require("../src/lib/platform")

local FIX = table.find(process.args, "--fix") ~= nil
local EXE = table.find(process.args, "--exe") ~= nil
local STUDIO = table.find(process.args, "--studio") ~= nil
local CORPUS = table.find(process.args, "--corpus") ~= nil
local EXE_PATH = "build/umbilical" .. platform.exeSuffix()
local CODE = {
	"src/main.luau",
	"src/cli.luau",
	"src/serve.luau",
	"src/test.luau",
	"src/mcp.luau",
	"src/lib",
	"scripts",
	"tests/unit.luau",
	"tests/examples.luau",
	"tests/native.luau",
	"tests/parity.luau",
	"tests/rojobugs.luau",
	"tests/serve.luau",
	"tests/soak.luau",
	"tests/watch.luau",
	"tests/mcp.luau",
	"tests/studio.luau",
	"tests/lib",
}
local ROBLOX_CODE = { "plugin", "tests/studio/runner.luau", "tests/studio/screens.luau" }
-- Roblox code of a project of its own, type-checked against that project's sourcemap.
local EXAMPLE_PROJECT = "examples/first-fix/default.project.json"
local EXAMPLE_CODE = { "examples/first-fix/src" }

-- Roblox type definitions for the plugin, pinned by commit and sha256 (the same as Subframe's).
local DEFS_REV = "0de6a18a0259de9596264e925c1bb4e12ad754e8"
local DEFS_URL =
	`https://raw.githubusercontent.com/JohnnyMorganz/luau-lsp/{DEFS_REV}/scripts/globalTypes.d.luau`
local DEFS_SHA256 = "ca53b8cb9bf82d66690805b5d3bbd8e04d684cef3fe544e1becd061a64ca3ab0"
local DEFS = "build/defs/globalTypes.d.luau"

local failed: { string } = {}

local function report(name: string, ok: boolean, started: number, output: string?)
	print(
		string.format("%s %s (%.0f ms)", if ok then "ok  " else "FAIL", name, (os.clock() - started) * 1000)
	)
	if not ok then
		if output then
			print(output)
		end
		table.insert(failed, name)
	elseif output then
		-- What a passing step wants seen anyway, such as what this machine could not check.
		for line in string.gmatch(output, "[^\r\n]+") do
			if string.sub(line, 1, 6) == "note: " then
				print(`     {line}`)
			end
		end
	end
end

-- A step that runs longer than this fails with the output it printed so far, instead of hanging until the CI job's
-- own timeout cancels it without a word. The slowest step takes about 2.5 minutes on CI (windows-11-arm).
local STEP_TIMEOUT = 6 * 60

local function step(name: string, program: string, args: { string }, timeoutSeconds: number?)
	local limit = timeoutSeconds or STEP_TIMEOUT
	local started = os.clock()
	local child = process.create(program, args)
	child.stdin:close()
	local output = ""
	local openStreams = 2
	local function drain(stream: typeof(child.stdout))
		task.spawn(function()
			while true do
				local chunk = stream:read()
				if chunk == nil or chunk == "" then
					break
				end
				output ..= chunk
			end
			openStreams -= 1
		end)
	end
	drain(child.stdout)
	drain(child.stderr)
	local status: { ok: boolean, code: number }? = nil
	task.spawn(function()
		status = child:status()
	end)
	while (status == nil or openStreams > 0) and os.clock() - started < limit do
		task.wait(0.05)
	end
	local result = status
	if result == nil or openStreams > 0 then
		-- Through a Rokit shim this stops only the shim (docs/engineering/facts.md): the process exits at the end of the check.
		child:kill()
		report(name, false, started, `{output}\n(stopped after {limit} s)`)
		return
	end
	-- luau-lsp exits 0 even when it reports errors.
	local ok = result.ok and not string.find(output, "%): %a*Error")
	report(name, ok, started, output)
end

local function defs(): boolean
	if fs.isFile(DEFS) and serde.hash("sha256", fs.readFile(DEFS)) == DEFS_SHA256 then
		return true
	end
	local started = os.clock()
	local ok, response = pcall(net.request, DEFS_URL)
	local good = ok and response.ok and serde.hash("sha256", response.body) == DEFS_SHA256
	if good then
		if not fs.isDir("build/defs") then
			fs.writeDir("build/defs")
		end
		fs.writeFile(DEFS, response.body)
	end
	report(
		"Roblox type definitions",
		good,
		started,
		`could not download {DEFS_URL} with sha256 {DEFS_SHA256}`
	)
	return good
end

local function concat(...: { string }): { string }
	local out: { string } = {}
	for _, list in { ... } do
		table.move(list, 1, #list, #out + 1, out)
	end
	return out
end

-- Lune typedefs for the @lune alias (.luaurc). `lune setup` also rewrites the .luaurc of its working folder, so it
-- runs in a scratch one (Subframe does the same).
local luneVersion = string.match(fs.readFile("rokit.toml"), 'lune%s*=%s*"[^@"]+@([^"]+)"') or "?"
local home = platform.homeDir()
if not fs.isDir(`{home}/.lune/.typedefs/{luneVersion}`) then
	if not fs.isDir("build/lune-setup") then
		fs.writeDir("build/lune-setup")
	end
	local started = os.clock()
	local result = process.exec("lune", { "setup" }, { cwd = "build/lune-setup" })
	report("lune setup (typedefs)", result.ok, started, result.stdout .. result.stderr)
end

step("icons", "lune", { "run", "scripts/icons.luau", "--check" })
step("plugin build", "lune", { "run", "scripts/plugin.luau" })
step("native helper", "lune", { "run", "scripts/native.luau" })
step(
	if FIX then "format" else "format check",
	"stylua",
	concat(if FIX then {} else { "--check" }, CODE, ROBLOX_CODE, EXAMPLE_CODE)
)
step("types", "luau-lsp", concat({ "analyze", "--platform=standard" }, CODE))
if defs() then
	step(
		"plugin sourcemap",
		"lune",
		{ "run", "src/main.luau", "sourcemap", "plugin.project.json", "-o", "build/plugin-sourcemap.json" }
	)
	step(
		"plugin types",
		"luau-lsp",
		concat({
			"analyze",
			"--platform=roblox",
			"--definitions=" .. DEFS,
			"--sourcemap=build/plugin-sourcemap.json",
		}, ROBLOX_CODE)
	)
	step(
		"examples sourcemap",
		"lune",
		-- Absolute paths: luau-lsp reads relative ones from the working folder, not the project's.
		{
			"run",
			"src/main.luau",
			"sourcemap",
			EXAMPLE_PROJECT,
			"--absolute",
			"-o",
			"build/examples-sourcemap.json",
		}
	)
	step(
		"examples types",
		"luau-lsp",
		concat({
			"analyze",
			"--platform=roblox",
			"--definitions=" .. DEFS,
			"--sourcemap=build/examples-sourcemap.json",
		}, EXAMPLE_CODE)
	)
end
step("unit tests", "lune", { "run", "tests/unit.luau" })
step("examples (lune run)", "lune", { "run", "tests/examples.luau" })
step("native helper tests (lune run)", "lune", { "run", "tests/native.luau" })
local parityArgs = { "run", "tests/parity.luau" }
if CORPUS then
	table.insert(parityArgs, "--corpus")
end
step("parity with rojo (lune run)", "lune", parityArgs, if CORPUS then 20 * 60 else nil)
step("serve end to end (lune run)", "lune", { "run", "tests/serve.luau" })
step("rojo bug suite (lune run)", "lune", { "run", "tests/rojobugs.luau" })
step("watch commands (lune run)", "lune", { "run", "tests/watch.luau" })
step("mcp end to end (lune run)", "lune", { "run", "tests/mcp.luau" })
if EXE then
	step(`build {EXE_PATH}`, "lune", { "run", "scripts/exe.luau" })
	step(`native helper tests ({EXE_PATH})`, "lune", { "run", "tests/native.luau", "--exe", EXE_PATH })
	local exeParityArgs = { "run", "tests/parity.luau", "--exe", EXE_PATH }
	if CORPUS then
		table.insert(exeParityArgs, "--corpus")
	end
	step(`parity with rojo ({EXE_PATH})`, "lune", exeParityArgs, if CORPUS then 20 * 60 else nil)
	step(`serve end to end ({EXE_PATH})`, "lune", { "run", "tests/serve.luau", "--exe", EXE_PATH })
	step(`rojo bug suite ({EXE_PATH})`, "lune", { "run", "tests/rojobugs.luau", "--exe", EXE_PATH })
	step(`watch commands ({EXE_PATH})`, "lune", { "run", "tests/watch.luau", "--exe", EXE_PATH })
	step(`mcp end to end ({EXE_PATH})`, "lune", { "run", "tests/mcp.luau", "--exe", EXE_PATH })
end
if STUDIO then
	if platform.findStudioExecutable() then
		local args = { "run", "tests/studio.luau" }
		if EXE then
			table.insert(args, "--exe")
			table.insert(args, EXE_PATH)
		end
		step("plugin in Roblox Studio", "lune", args, 15 * 60)
	else
		print("skip plugin in Roblox Studio (Roblox Studio is not installed)")
	end
end

if #failed > 0 then
	print(`CHECK FAILED: {table.concat(failed, ", ")}`)
	process.exit(1)
end
print("CHECK OK")
process.exit(0)
