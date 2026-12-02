--!strict
-- Umbilical command line. Bundled with darklua and compiled with `lune build` into umbilical.exe
-- (scripts/exe.luau); `lune run src/main.luau <command>` runs it from source.

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local stdio = require("@lune/stdio")

local dom = require("./lib/dom")
local pathLib = require("./lib/path")
local projectLib = require("./lib/project")
local snapshotLib = require("./lib/snapshot")
local serveLib = require("./serve")
local sourcemapLib = require("./lib/sourcemap")
local vfsLib = require("./lib/vfs")

local VERSION = "0.1.0-dev"

local USAGE = [[
Umbilical: build, sync, test and MCP bridge between files, AI agents and Roblox Studio.

Usage: umbilical <command> [options]

Commands:
  build [PROJECT] -o <FILE>    Build a place (.rbxl, .rbxlx) or model (.rbxm, .rbxmx) from a project
  sourcemap [PROJECT]          Write the sourcemap luau-lsp reads (stdout, or -o <FILE>)
      --include-non-scripts    Keep instances that are neither scripts nor contain scripts
      --absolute               Absolute file paths
  serve [PROJECT]              Sync the project into Studio (the Umbilical plugin connects to it)
      --port <PORT>            Port on 127.0.0.1 (default: servePort, or 34873)
  plugin install               Install the Umbilical Studio plugin (Studio loads it when it starts)
  version                      Print the version

PROJECT is a *.project.json file or a folder with default.project.json (default: the current folder).
]]

type Args = {
	positional: { string },
	options: { [string]: string | boolean },
}

local VALUE_OPTIONS = { output = true, port = true }
local SHORT = { o = "output" }

local function fail(message: string): never
	stdio.ewrite(`error: {message}\n`)
	return process.exit(1)
end

local function parseArgs(raw: { string }, allowed: { [string]: boolean }): Args
	local args: Args = { positional = {}, options = {} }
	local i = 1
	while i <= #raw do
		local arg = raw[i]
		local long, inline = string.match(arg, "^%-%-([%w%-]+)=(.*)$")
		local name = long or string.match(arg, "^%-%-([%w%-]+)$")
		if not name then
			local short = string.match(arg, "^%-(%a)$")
			name = if short then SHORT[short] or short else nil
		end
		if name then
			if not allowed[name] then
				fail(`unknown option {arg}`)
			end
			if VALUE_OPTIONS[name] then
				local value = inline or raw[i + 1]
				if value == nil then
					fail(`{arg} needs a value`)
				end
				args.options[name] = value
				if not inline then
					i += 1
				end
			else
				args.options[name] = true
			end
		else
			table.insert(args.positional, arg)
		end
		i += 1
	end
	if #args.positional > 1 then
		fail(`unexpected argument {args.positional[2]}`)
	end
	return args
end

local function ensureParent(filePath: string)
	local parent = pathLib.parent(filePath)
	if parent ~= "." and not fs.isDir(parent) then
		fs.writeDir(parent)
	end
end

local function milliseconds(start: number): string
	return string.format("%.0f ms", (os.clock() - start) * 1000)
end

local function build(raw: { string })
	local args = parseArgs(raw, { output = true })
	local output = args.options.output
	if type(output) ~= "string" then
		fail("build needs an output file: umbilical build [PROJECT] -o <FILE>")
		return
	end
	local kind = dom.outputKind(output)
	if not kind then
		fail(`{output}: the output must end in .rbxl, .rbxlx, .rbxm or .rbxmx`)
		return
	end
	local start = os.clock()
	local projectPath = projectLib.locate(args.positional[1])
	local root = snapshotLib.fromProject(projectPath)
	local contents = dom.serialize(root, kind :: dom.OutputKind)
	local outputPath = pathLib.absolute(output)
	ensureParent(outputPath)
	fs.writeFile(outputPath, contents)
	print(
		`built {pathLib.display(outputPath)}: {snapshotLib.count(root)} instances, {#contents} bytes, {milliseconds(
			start
		)}`
	)
end

local function sourcemap(raw: { string })
	local args = parseArgs(raw, { output = true, ["include-non-scripts"] = true, absolute = true })
	local projectPath = projectLib.locate(args.positional[1])
	local files = vfsLib.new()
	local root, project = snapshotLib.fromProject(projectPath, files)
	local encoded = sourcemapLib.encode(root, project.folder, {
		includeNonScripts = args.options["include-non-scripts"] == true,
		absolute = args.options.absolute == true,
	}, files)
	local output = args.options.output
	if type(output) == "string" then
		local outputPath = pathLib.absolute(output)
		ensureParent(outputPath)
		fs.writeFile(outputPath, encoded)
		print(`Created sourcemap at {output}`)
	else
		print(encoded)
	end
end

local function serveCommand(raw: { string })
	local args = parseArgs(raw, { port = true })
	local port: number? = nil
	if args.options.port ~= nil then
		port = tonumber(args.options.port)
		if not port then
			fail(`--port needs a number`)
		end
	end
	serveLib.run(projectLib.locate(args.positional[1]), { port = port, version = VERSION })
end

local function pluginCommand(raw: { string })
	if raw[1] ~= "install" or #raw > 1 then
		fail("usage: umbilical plugin install")
		return
	end
	-- Generated by scripts/plugin.luau (lune run scripts/plugin.luau when running from source).
	local hex: string = require("./generated/plugin") :: any
	local model = string.gsub(hex, "%x%x", function(byte: string): string
		return string.char(tonumber(byte, 16) :: number)
	end)
	local folder = roblox.studioPluginPath()
	if not fs.isDir(folder) then
		fs.writeDir(folder)
	end
	local target = pathLib.join(folder, "Umbilical.rbxm")
	fs.writeFile(target, model)
	print(`installed the Umbilical plugin ({VERSION}) in {target}; Studio loads it when it starts`)
end

local COMMANDS: { [string]: (args: { string }) -> () } = {
	plugin = pluginCommand,
	build = build,
	sourcemap = sourcemap,
	serve = serveCommand,
	version = function()
		print(`umbilical {VERSION}`)
	end,
}

local command = process.args[1]
if command == nil or command == "help" or command == "--help" or command == "-h" then
	stdio.write(USAGE)
	process.exit(if command == nil then 1 else 0)
elseif command == "--version" or command == "-V" then
	command = "version"
end

local handler: ((args: { string }) -> ())? = COMMANDS[command :: string]
if not handler then
	fail(`unknown command {command}; see umbilical help`)
	return
end

local rest = table.move(process.args, 2, #process.args, 1, {})
local ok: boolean, err: any = pcall(handler :: (args: { string }) -> (), rest)
if not ok then
	fail(tostring(err))
end
