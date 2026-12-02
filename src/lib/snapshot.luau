--!strict
-- Files and project nodes to a snapshot: a plain tree of instances (name, class, resolved property values,
-- children) plus the files each one came from. `build` turns it into Roblox instances, `sourcemap` into
-- luau-lsp's sourcemap, and `serve` will diff two snapshots.
--
-- The rules follow Rojo 7.7 (src/snapshot_middleware): same instance names, classes, child order and relevant
-- paths, so the output matches `rojo build` and `rojo sourcemap`.

local fs = require("@lune/fs")
local roblox = require("@lune/roblox")

local glob = require("./glob")
local jsonc = require("./jsonc")
local pathLib = require("./path")
local projectLib = require("./project")
local values = require("./values")
local vfsLib = require("./vfs")

local R = roblox :: any

local snapshot = {}

export type Snapshot = {
	name: string,
	className: string,
	-- Resolved values. "Attributes" holds a map of attribute values and "Tags" an array of tags.
	properties: { [string]: any },
	children: { Snapshot },
	-- Absolute paths that define this instance, in Rojo's order; some may not exist (sourcemap keeps the files
	-- that do).
	relevantPaths: { string },
	ignoreUnknownInstances: boolean,
}

type IgnoreRule = { glob: glob.Glob, base: string }

type Context = {
	ignoreRules: { IgnoreRule },
	emitLegacyScripts: boolean,
	vfs: vfsLib.Vfs,
}

type ScriptType = "Server" | "Client" | "Module" | "Plugin"

local INIT_FILES: { { file: string, kind: ScriptType } } = {
	{ file = "init.luau", kind = "Module" },
	{ file = "init.lua", kind = "Module" },
	{ file = "init.server.luau", kind = "Server" },
	{ file = "init.server.lua", kind = "Server" },
	{ file = "init.client.luau", kind = "Client" },
	{ file = "init.client.lua", kind = "Client" },
	{ file = "init.plugin.lua", kind = "Plugin" },
	{ file = "init.plugin.luau", kind = "Plugin" },
}

-- A directory's relevant paths, in Rojo's order (dir.rs).
local DIR_RELEVANT = {
	"init.lua",
	"init.luau",
	"init.server.lua",
	"init.server.luau",
	"init.client.lua",
	"init.client.luau",
	"init.plugin.lua",
	"init.plugin.luau",
	"init.csv",
}

local SKIPPED_FILES: { [string]: boolean } = { ["init.csv"] = true }
for _, init in INIT_FILES do
	SKIPPED_FILES[init.file] = true
end

type FileRule = { suffix: string, kind: string, trim: boolean }

-- Rojo's default sync rules, in order. `trim` removes the suffix from the name, otherwise the last extension.
local FILE_RULES: { FileRule } = {
	{ suffix = ".server.lua", kind = "Server", trim = true },
	{ suffix = ".server.luau", kind = "Server", trim = true },
	{ suffix = ".client.lua", kind = "Client", trim = true },
	{ suffix = ".client.luau", kind = "Client", trim = true },
	{ suffix = ".plugin.lua", kind = "Plugin", trim = true },
	{ suffix = ".plugin.luau", kind = "Plugin", trim = true },
	{ suffix = ".lua", kind = "Module", trim = false },
	{ suffix = ".luau", kind = "Module", trim = false },
	{ suffix = ".project.json", kind = "Project", trim = true },
	{ suffix = ".project.jsonc", kind = "Project", trim = true },
	{ suffix = ".model.json", kind = "unsupported", trim = true },
	{ suffix = ".model.jsonc", kind = "unsupported", trim = true },
	{ suffix = ".meta.json", kind = "ignore", trim = true },
	{ suffix = ".meta.jsonc", kind = "ignore", trim = true },
	{ suffix = ".json", kind = "unsupported", trim = true },
	{ suffix = ".jsonc", kind = "unsupported", trim = true },
	{ suffix = ".toml", kind = "unsupported", trim = false },
	{ suffix = ".csv", kind = "unsupported", trim = false },
	{ suffix = ".txt", kind = "Text", trim = false },
	{ suffix = ".rbxmx", kind = "unsupported", trim = false },
	{ suffix = ".rbxm", kind = "unsupported", trim = false },
	{ suffix = ".yml", kind = "unsupported", trim = false },
	{ suffix = ".yaml", kind = "unsupported", trim = false },
}

-- Rojo's NeedsPivotMigration workaround (src/snapshot/tree.rs): Model and its subclasses get
-- NeedsPivotMigration = false so pivots build correctly.
local PIVOT_CLASSES: { [string]: boolean } = {
	Model = true,
	Actor = true,
	Tool = true,
	HopperBin = true,
	Flag = true,
	WorldModel = true,
	Workspace = true,
	Status = true,
}

local function fail(message: string): never
	error(message, 0)
end

local function endsWith(text: string, suffix: string): boolean
	return #text >= #suffix and string.sub(text, -#suffix) == suffix
end

local function new(name: string, className: string, relevantPaths: { string }): Snapshot
	return {
		name = name,
		className = className,
		properties = {},
		children = {},
		relevantPaths = relevantPaths,
		ignoreUnknownInstances = false,
	}
end

local function isIgnored(context: Context, filePath: string): boolean
	local ignored = false
	for _, rule in context.ignoreRules do
		local relative = pathLib.stripPrefix(filePath, rule.base)
		if relative and glob.matches(rule.glob, relative) then
			ignored = not rule.glob.negated
		end
	end
	return ignored
end

local function setProperty(target: Snapshot, propName: string, raw: any, origin: string)
	local ok, value = pcall(values.resolve, target.className, propName, raw)
	if not ok then
		fail(`{origin}: {value}`)
	end
	target.properties[propName] = value
end

local function setAttributes(target: Snapshot, raw: any, origin: string)
	local ok, value = pcall(values.resolve, "Instance", values.ATTRIBUTES, raw)
	if not ok then
		fail(`{origin}: {value}`)
	end
	target.properties[values.ATTRIBUTES] = value
end

-- `<name>.meta.json` next to a file, or `init.meta.json` in a folder (meta_file.rs).
local function applyMeta(context: Context, target: Snapshot, metaPath: string, isDirectory: boolean)
	if vfsLib.isFile(context.vfs, metaPath) then
		local origin = pathLib.display(metaPath)
		local raw = jsonc.readFile(metaPath)
		if type(raw) ~= "table" then
			fail(`{origin}: a meta file must be a JSON object`)
		end
		if raw.ignoreUnknownInstances ~= nil then
			target.ignoreUnknownInstances = raw.ignoreUnknownInstances == true
		end
		if isDirectory and type(raw.className) == "string" then
			if target.className ~= "Folder" then
				fail(
					`{origin}: className in init.meta.json can only be specified if the affected directory would turn into a Folder instance`
				)
			end
			target.className = raw.className
		end
		if type(raw.properties) == "table" then
			for propName, value in raw.properties do
				setProperty(target, propName, value, origin)
			end
		end
		if type(raw.attributes) == "table" and next(raw.attributes) ~= nil then
			setAttributes(target, raw.attributes, origin)
		end
	end
	table.insert(target.relevantPaths, metaPath)
end

local function applyAdjacentMeta(context: Context, target: Snapshot, filePath: string, name: string)
	local folder = pathLib.parent(filePath)
	applyMeta(context, target, pathLib.join(folder, name .. ".meta.json"), false)
	applyMeta(context, target, pathLib.join(folder, name .. ".meta.jsonc"), false)
end

local function applyDirectoryMeta(context: Context, target: Snapshot, folder: string)
	applyMeta(context, target, pathLib.join(folder, "init.meta.json"), true)
	applyMeta(context, target, pathLib.join(folder, "init.meta.jsonc"), true)
end

local function readSource(filePath: string): string
	local contents = fs.readFile(filePath)
	if not utf8.len(contents) then
		fail(`{pathLib.display(filePath)}: not valid UTF-8`)
	end
	return (string.gsub(contents, "\r\n", "\n"))
end

local function snapshotScript(context: Context, filePath: string, name: string, kind: ScriptType): Snapshot
	local className = "ModuleScript"
	local runContext: string? = nil
	if kind == "Server" then
		className = "Script"
		runContext = if context.emitLegacyScripts then "Legacy" else "Server"
	elseif kind == "Client" then
		className = if context.emitLegacyScripts then "LocalScript" else "Script"
		runContext = if context.emitLegacyScripts then nil else "Client"
	elseif kind == "Plugin" then
		className = "Script"
		runContext = "Plugin"
	end
	local result = new(name, className, { filePath })
	result.properties.Source = readSource(filePath)
	if runContext then
		result.properties.RunContext = R.Enum.RunContext[runContext]
	end
	applyAdjacentMeta(context, result, filePath, name)
	return result
end

local snapshotPath: (context: Context, target: string) -> Snapshot?
local snapshotProjectFile: (context: Context, filePath: string, name: string?) -> (Snapshot, projectLib.Project)

local function snapshotDirNoMeta(context: Context, folder: string, name: string): Snapshot
	local relevant = { folder }
	for _, file in DIR_RELEVANT do
		table.insert(relevant, pathLib.join(folder, file))
	end
	local result = new(name, "Folder", relevant)
	local entries = vfsLib.readDir(context.vfs, folder)
	for _, entry in entries do
		local entryPath = pathLib.join(folder, entry)
		if isIgnored(context, entryPath) then
			continue
		end
		local child = snapshotPath(context, entryPath)
		if child then
			table.insert(result.children, child)
		end
	end
	return result
end

local function snapshotDir(context: Context, folder: string): Snapshot
	local name = pathLib.fileName(folder)
	for _, projectName in projectLib.DEFAULT_NAMES do
		local projectPath = pathLib.join(folder, projectName)
		if vfsLib.isFile(context.vfs, projectPath) then
			return (snapshotProjectFile(context, projectPath, name))
		end
	end
	for _, init in INIT_FILES do
		local initPath = pathLib.join(folder, init.file)
		if vfsLib.isFile(context.vfs, initPath) then
			-- lua.rs, snapshot_lua_init: the script takes the folder's children and relevant paths.
			local dir = snapshotDirNoMeta(context, folder, name)
			local script = snapshotScript(context, initPath, name, init.kind)
			script.children = dir.children
			script.relevantPaths = dir.relevantPaths
			script.ignoreUnknownInstances = dir.ignoreUnknownInstances
			applyDirectoryMeta(context, script, folder)
			return script
		end
	end
	if vfsLib.isFile(context.vfs, pathLib.join(folder, "init.csv")) then
		fail(`{pathLib.display(folder)}: init.csv (LocalizationTable) is not supported by Umbilical yet`)
	end
	local result = snapshotDirNoMeta(context, folder, name)
	applyDirectoryMeta(context, result, folder)
	return result
end

local function snapshotFile(context: Context, filePath: string): Snapshot?
	local fileName = pathLib.fileName(filePath)
	if SKIPPED_FILES[fileName] then
		return nil
	end
	for _, rule in FILE_RULES do
		if not endsWith(fileName, rule.suffix) then
			continue
		end
		local name = if rule.trim
			then string.sub(fileName, 1, #fileName - #rule.suffix)
			else (string.match(fileName, "^(.+)%.[^.]*$") or fileName)
		local kind = rule.kind
		if kind == "ignore" then
			return nil
		elseif kind == "unsupported" then
			fail(`{pathLib.display(filePath)}: {rule.suffix} files are not supported by Umbilical yet`)
		elseif kind == "Project" then
			return (snapshotProjectFile(context, filePath, name))
		elseif kind == "Text" then
			local result = new(name, "StringValue", { filePath })
			result.properties.Value = fs.readFile(filePath)
			applyAdjacentMeta(context, result, filePath, name)
			return result
		end
		return snapshotScript(context, filePath, name, kind :: ScriptType)
	end
	return nil
end

snapshotPath = function(context: Context, target: string): Snapshot?
	if vfsLib.isDir(context.vfs, target) then
		return snapshotDir(context, target)
	elseif vfsLib.isFile(context.vfs, target) then
		return snapshotFile(context, target)
	end
	return nil
end

-- project.rs, infer_class_name.
local function inferClassName(name: string, parentClass: string?): string?
	if parentClass == "DataModel" then
		return if values.isService(name) then name else nil
	elseif parentClass == "StarterPlayer" then
		return if name == "StarterPlayerScripts" or name == "StarterCharacterScripts" then name else nil
	elseif parentClass == "Workspace" then
		return if name == "Terrain" then name else nil
	end
	return nil
end

local function snapshotNode(
	context: Context,
	project: projectLib.Project,
	name: string,
	node: projectLib.ProjectNode,
	parentClass: string?
): Snapshot?
	local origin = pathLib.display(project.filePath)
	local fromPath: Snapshot? = nil
	if node.path then
		fromPath = snapshotPath(context, pathLib.join(project.folder, node.path.path))
	end

	local inferred = inferClassName(name, parentClass)
	local pathClass = if fromPath then fromPath.className else nil
	local className: string
	if node.className and pathClass then
		if pathClass ~= "Folder" then
			fail(
				`{origin}: the class of "{name}" is set in the project ({node.className}) and by $path ({pathClass}); with both, $path must be a folder`
			)
		end
		className = node.className
	elseif node.className then
		className = node.className
	elseif pathClass then
		className = if pathClass == "Folder" and inferred then inferred else pathClass
	elseif inferred then
		className = inferred
	elseif node.path and node.path.optional then
		return nil
	elseif node.path then
		fail(
			`{origin}: $path of "{name}" does not exist or is not a file Umbilical understands: {node.path.path}`
		)
	else
		fail(`{origin}: "{name}" needs $className, $path, or the name of a known service`)
	end

	local result = new(name, className, {})
	if fromPath then
		result.properties = fromPath.properties
		result.children = fromPath.children
		result.relevantPaths = fromPath.relevantPaths
		result.ignoreUnknownInstances = fromPath.ignoreUnknownInstances
	end

	for _, child in node.children do
		local childSnapshot = snapshotNode(context, project, child.name, child.node, className)
		if childSnapshot then
			table.insert(result.children, childSnapshot)
		end
	end

	local propNames: { string } = {}
	for propName in node.properties do
		table.insert(propNames, propName)
	end
	table.sort(propNames)
	for _, propName in propNames do
		local where = `{origin}: {name}.$properties`
		local ok, value = pcall(values.resolve, className, propName, node.properties[propName])
		if not ok then
			fail(`{where}: {value}`)
		end
		if propName == "Name" or propName == "Parent" then
			print(`warning: {where}: {propName} cannot be set in $properties, ignored`)
			continue
		end
		result.properties[propName] = value
	end
	if node.attributes and next(node.attributes) ~= nil then
		setAttributes(result, node.attributes, `{origin}: {name}.$attributes`)
	end

	if node.ignoreUnknownInstances ~= nil then
		result.ignoreUnknownInstances = node.ignoreUnknownInstances
	elseif node.path == nil then
		result.ignoreUnknownInstances = true
	end
	return result
end

-- project.rs, snapshot_project: nested projects add their ignore globs and choose legacy scripts.
snapshotProjectFile = function(
	context: Context,
	filePath: string,
	name: string?
): (Snapshot, projectLib.Project)
	local project = projectLib.load(filePath, name)
	local inner: Context = {
		ignoreRules = table.clone(context.ignoreRules),
		emitLegacyScripts = if project.emitLegacyScripts == nil then true else project.emitLegacyScripts,
		vfs = context.vfs,
	}
	for _, pattern in project.globIgnorePaths do
		table.insert(inner.ignoreRules, { glob = pattern, base = project.folder })
	end
	local result = snapshotNode(inner, project, project.name, project.tree, nil)
	if not result then
		return fail(`{pathLib.display(filePath)}: the project tree is empty`)
	end
	table.insert(result.relevantPaths, filePath)
	return result, project
end

-- The snapshot of a whole project, from the absolute path of its project file.
function snapshot.fromProject(projectPath: string, files: vfsLib.Vfs?): (Snapshot, projectLib.Project)
	local context = { ignoreRules = {}, emitLegacyScripts = true, vfs = files or vfsLib.new() }
	return snapshotProjectFile(context, projectPath, nil)
end

function snapshot.needsPivotMigration(className: string): boolean
	return PIVOT_CLASSES[className] == true
end

function snapshot.count(root: Snapshot): number
	local total = 1
	for _, child in root.children do
		total += snapshot.count(child)
	end
	return total
end

return snapshot
