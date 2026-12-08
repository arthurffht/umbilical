--!strict
-- Files and project nodes to a snapshot: a plain tree of instances (name, class, resolved property values,
-- children) plus the files each one came from. `build` turns it into Roblox instances, `sourcemap` into
-- luau-lsp's sourcemap, and `serve` will diff two snapshots.
--
-- The rules follow Rojo 7.7 (src/snapshot_middleware): same instance names, classes, child order and relevant
-- paths, so the output matches `rojo build` and `rojo sourcemap`.

local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local stdio = require("@lune/stdio")

local glob = require("./glob")
local pathLib = require("./path")
local projectLib = require("./project")
local values = require("./values")
local vfsLib = require("./vfs")

local common = require("./middleware/common")
local csv = require("./middleware/csv")
local json = require("./middleware/json")
local toml = require("./middleware/toml")
local yaml = require("./middleware/yaml")
local jsonModel = require("./middleware/json_model")
local rbxm = require("./middleware/rbxm")

local R = roblox :: any

local snapshot = {}

export type Snapshot = common.Snapshot
export type ModelSource = common.ModelSource
export type NodeOrigin = {
	kind: "projectNode" | "dir" | "file",
	context: Context,
	project: projectLib.Project?,
	projectNode: projectLib.ProjectNode?,
	nodeName: string?,
	parentClass: string?,
	folder: string?,
	filePath: string?,
}
export type OriginMap = {
	nodes: { [Snapshot]: NodeOrigin },
	projectFiles: { [string]: boolean },
	pendingOptionalPaths: { [string]: boolean },
}
export type Options = {
	sourcemapOnly: boolean?,
	trackOrigins: boolean?,
}
export type Context = common.Context

type ScriptType =
	"Server"
	| "Client"
	| "Module"
	| "Plugin"
	| "LegacyServer"
	| "LegacyClient"
	| "RunContextServer"
	| "RunContextClient"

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

-- A directory's relevant paths, in Rojo's order (dir.rs). All lowercase.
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

local function makeSyncRule(use: string, suffix: string?): common.SyncRule
	return {
		include = glob.plain("*"),
		exclude = nil,
		use = use,
		suffix = suffix,
		base = nil,
	}
end

-- Rojo's default sync rules (src/snapshot_middleware/mod.rs, default_sync_rules), matched by suffix.
local RULE_SERVER_LUA = makeSyncRule("ServerScript", ".server.lua")
local RULE_SERVER_LUAU = makeSyncRule("ServerScript", ".server.luau")
local RULE_CLIENT_LUA = makeSyncRule("ClientScript", ".client.lua")
local RULE_CLIENT_LUAU = makeSyncRule("ClientScript", ".client.luau")
local RULE_PLUGIN_LUA = makeSyncRule("PluginScript", ".plugin.lua")
local RULE_PLUGIN_LUAU = makeSyncRule("PluginScript", ".plugin.luau")
local RULE_MODULE = makeSyncRule("ModuleScript")
local RULE_PROJECT_JSON = makeSyncRule("Project", ".project.json")
local RULE_PROJECT_JSONC = makeSyncRule("Project", ".project.jsonc")
local RULE_MODEL_JSON = makeSyncRule("JsonModel", ".model.json")
local RULE_MODEL_JSONC = makeSyncRule("JsonModel", ".model.jsonc")
local RULE_JSON = makeSyncRule("Json", ".json")
local RULE_JSONC = makeSyncRule("Json", ".jsonc")
local RULE_TOML = makeSyncRule("Toml")
local RULE_CSV = makeSyncRule("Csv")
local RULE_TEXT = makeSyncRule("Text")
local RULE_RBXMX = makeSyncRule("Rbxmx")
local RULE_RBXM = makeSyncRule("Rbxm")
local RULE_YAML = makeSyncRule("Yaml")

local SCRIPT_KIND: { [string]: ScriptType } = {
	ServerScript = "Server",
	ClientScript = "Client",
	ModuleScript = "Module",
	PluginScript = "Plugin",
	LegacyServerScript = "LegacyServer",
	LegacyClientScript = "LegacyClient",
	RunContextServerScript = "RunContextServer",
	RunContextClientScript = "RunContextClient",
}

-- File middlewares by Rojo's middleware name (src/snapshot_middleware/mod.rs, enum Middleware), each in its own
-- module under ./middleware. Scripts, projects and text files are handled here. A kind without an entry is reported
-- as not supported yet.
local MIDDLEWARE: { [string]: common.Middleware } = {
	Csv = csv.snapshot,
	Json = json.snapshot,
	Toml = toml.snapshot,
	Yaml = yaml.snapshot,
	JsonModel = jsonModel,
	Rbxm = rbxm.rbxm,
	Rbxmx = rbxm.rbxmx,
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

local fail = common.fail
local new = common.new
local applyAdjacentMeta = common.applyAdjacentMeta
local applyDirectoryMeta = common.applyDirectoryMeta
local setAttributes = common.setAttributes

local function endsWith(text: string, suffix: string): boolean
	return suffix == "" or (#text >= #suffix and string.sub(text, -#suffix) == suffix)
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

local function snapshotScript(
	context: Context,
	filePath: string,
	name: string,
	kind: ScriptType,
	folder: string?,
	listing: vfsLib.Listing?
): Snapshot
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
	elseif kind == "LegacyServer" then
		className = "Script"
		runContext = "Legacy"
	elseif kind == "LegacyClient" then
		className = "LocalScript"
	elseif kind == "RunContextServer" then
		className = "Script"
		runContext = "Server"
	elseif kind == "RunContextClient" then
		className = "Script"
		runContext = "Client"
	end
	local result = new(name, className, { filePath })
	if not context.sourcemapOnly then
		result.properties.Source = common.readSource(filePath)
		if runContext then
			result.properties.RunContext = R.Enum.RunContext[runContext]
		end
	end
	applyAdjacentMeta(context, result, filePath, name, folder, listing)
	return result
end

local snapshotPath: (context: Context, target: string) -> Snapshot?
local snapshotFile: (
	context: Context,
	filePath: string,
	fileName: string?,
	folder: string?,
	listing: vfsLib.Listing?
) -> Snapshot?
local snapshotProjectFile: (context: Context, filePath: string, name: string?) -> (Snapshot?, projectLib.Project)

local function snapshotDirNoMeta(
	context: Context,
	folder: string,
	name: string,
	listing: vfsLib.Listing
): Snapshot
	local relevant = { folder }
	for _, file in DIR_RELEVANT do
		local relPath = pathLib.joinChild(folder, file)
		if not listing.lower[file] then
			vfsLib.markNone(context.vfs, relPath)
		end
		table.insert(relevant, relPath)
	end
	local result = new(name, "Folder", relevant)
	local hasIgnore = #context.ignoreRules > 0
	for _, entry in listing.names do
		local entryPath = pathLib.joinChild(folder, entry)
		if hasIgnore and isIgnored(context, entryPath) then
			continue
		end
		local entryKind = vfsLib.entryKind(context.vfs, entryPath)
		local child: Snapshot?
		if entryKind == "dir" then
			child = snapshotPath(context, entryPath)
		else
			child = snapshotFile(context, entryPath, entry, folder, listing)
		end
		if child then
			table.insert(result.children, child)
		end
	end
	return result
end

local function snapshotDir(context: Context, folder: string): Snapshot?
	local name = pathLib.fileName(folder)
	local listing = vfsLib.readDirListing(context.vfs, folder)
	for _, projectName in projectLib.DEFAULT_NAMES do
		if listing.lower[projectName] then
			local projectPath = pathLib.joinChild(folder, projectName)
			if vfsLib.isFileInListing(context.vfs, listing, projectName, projectPath) then
				return (snapshotProjectFile(context, projectPath, name))
			end
		end
	end
	for _, init in INIT_FILES do
		if listing.lower[init.file] then
			local initPath = pathLib.joinChild(folder, init.file)
			if vfsLib.isFileInListing(context.vfs, listing, init.file, initPath) then
				-- lua.rs, snapshot_lua_init: the script takes the folder's children and relevant paths.
				local dir = snapshotDirNoMeta(context, folder, name, listing)
				local script = snapshotScript(context, initPath, name, init.kind, folder, listing)
				script.children = dir.children
				script.relevantPaths = dir.relevantPaths
				script.ignoreUnknownInstances = dir.ignoreUnknownInstances
				script.refId = nil
				applyDirectoryMeta(context, script, folder, listing)
				if context.origins then
					(context.origins :: OriginMap).nodes[script] = {
						kind = "dir",
						context = context,
						folder = folder,
					}
				end
				return script
			end
		end
	end
	if listing.lower["init.csv"] then
		local initCsvPath = pathLib.joinChild(folder, "init.csv")
		if vfsLib.isFileInListing(context.vfs, listing, "init.csv", initCsvPath) then
			-- csv.rs, snapshot_csv_init: the LocalizationTable keeps the folder's children and relevant paths.
			local dir = snapshotDirNoMeta(context, folder, name, listing)
			local tableSnapshot = new(name, "LocalizationTable", dir.relevantPaths)
			if not context.sourcemapOnly then
				tableSnapshot.properties.Contents = csv.convertContents(initCsvPath)
			end
			tableSnapshot.children = dir.children
			tableSnapshot.ignoreUnknownInstances = dir.ignoreUnknownInstances
			applyDirectoryMeta(context, tableSnapshot, folder, listing)
			if context.origins then
				(context.origins :: OriginMap).nodes[tableSnapshot] = {
					kind = "dir",
					context = context,
					folder = folder,
				}
			end
			return tableSnapshot
		end
	end
	local result = snapshotDirNoMeta(context, folder, name, listing)
	applyDirectoryMeta(context, result, folder, listing)
	if context.origins then
		(context.origins :: OriginMap).nodes[result] = {
			kind = "dir",
			context = context,
			folder = folder,
		}
	end
	return result
end

local function ruleMatches(rule: common.SyncRule, filePath: string): boolean
	local target: string? = if rule.base then pathLib.stripPrefix(filePath, rule.base) else filePath
	if not target then
		return false
	end
	if rule.exclude and glob.matches(rule.exclude, target) then
		return false
	end
	return glob.matches(rule.include, target)
end

local function matchDefaultSyncRule(fileName: string): common.SyncRule?
	local len = #fileName
	if len == 0 then
		return nil
	end
	local last = string.byte(fileName, len)
	if last == 117 then -- 'u' -> .luau
		if endsWith(fileName, ".luau") then
			if endsWith(fileName, ".server.luau") then
				return RULE_SERVER_LUAU
			elseif endsWith(fileName, ".client.luau") then
				return RULE_CLIENT_LUAU
			elseif endsWith(fileName, ".plugin.luau") then
				return RULE_PLUGIN_LUAU
			end
			return RULE_MODULE
		end
	elseif last == 97 then -- 'a' -> .lua
		if endsWith(fileName, ".lua") then
			if endsWith(fileName, ".server.lua") then
				return RULE_SERVER_LUA
			elseif endsWith(fileName, ".client.lua") then
				return RULE_CLIENT_LUA
			elseif endsWith(fileName, ".plugin.lua") then
				return RULE_PLUGIN_LUA
			end
			return RULE_MODULE
		end
	elseif last == 110 then -- 'n' -> .json
		if endsWith(fileName, ".json") then
			if endsWith(fileName, ".project.json") then
				return RULE_PROJECT_JSON
			elseif endsWith(fileName, ".model.json") then
				return RULE_MODEL_JSON
			elseif not endsWith(fileName, ".meta.json") then
				return RULE_JSON
			end
		end
	elseif last == 99 then -- 'c' -> .jsonc
		if endsWith(fileName, ".jsonc") then
			if endsWith(fileName, ".project.jsonc") then
				return RULE_PROJECT_JSONC
			elseif endsWith(fileName, ".model.jsonc") then
				return RULE_MODEL_JSONC
			elseif not endsWith(fileName, ".meta.jsonc") then
				return RULE_JSONC
			end
		end
	elseif last == 108 then -- 'l' -> .toml / .yml / .yaml
		if endsWith(fileName, ".toml") then
			return RULE_TOML
		elseif endsWith(fileName, ".yml") or endsWith(fileName, ".yaml") then
			return RULE_YAML
		end
	elseif last == 118 then -- 'v' -> .csv
		if endsWith(fileName, ".csv") then
			return RULE_CSV
		end
	elseif last == 116 then -- 't' -> .txt
		if endsWith(fileName, ".txt") then
			return RULE_TEXT
		end
	elseif last == 120 then -- 'x' -> .rbxmx
		if endsWith(fileName, ".rbxmx") then
			return RULE_RBXMX
		end
	elseif last == 109 then -- 'm' -> .rbxm
		if endsWith(fileName, ".rbxm") then
			return RULE_RBXM
		end
	end
	return nil
end

local function findSyncRule(context: Context, filePath: string, fileName: string): common.SyncRule?
	for _, rule in context.syncRules do
		if ruleMatches(rule, filePath) then
			return rule
		end
	end
	return matchDefaultSyncRule(fileName)
end

local function instanceNameForRule(fileName: string, suffix: string?): string
	if suffix ~= nil then
		if endsWith(fileName, suffix) then
			return string.sub(fileName, 1, #fileName - #suffix)
		end
		return fileName
	end
	return string.match(fileName, "^(.+)%.[^.]*$") or fileName
end

snapshotFile = function(
	context: Context,
	filePath: string,
	knownName: string?,
	folder: string?,
	listing: vfsLib.Listing?
): Snapshot?
	local fileName = knownName or pathLib.fileName(filePath)
	if SKIPPED_FILES[fileName] then
		return nil
	end
	local rule = findSyncRule(context, filePath, fileName)
	if not rule then
		return nil
	end
	local name = instanceNameForRule(fileName, rule.suffix)
	local kind = rule.use
	local result: Snapshot? = nil
	if kind == "Ignore" then
		return nil
	elseif kind == "Project" then
		return (snapshotProjectFile(context, filePath, name))
	elseif kind == "Text" then
		local textSnap = new(name, "StringValue", { filePath })
		if not context.sourcemapOnly then
			local contents = fs.readFile(filePath)
			if not utf8.len(contents) then
				fail(`{pathLib.display(filePath)}: not valid UTF-8`)
			end
			textSnap.properties.Value = contents
		end
		applyAdjacentMeta(context, textSnap, filePath, name, folder, listing)
		result = textSnap
	else
		local scriptKind = SCRIPT_KIND[kind]
		if scriptKind then
			result = snapshotScript(context, filePath, name, scriptKind :: ScriptType, folder, listing)
		else
			local middleware = MIDDLEWARE[kind]
			if not middleware then
				local label = rule.suffix or kind
				fail(`{pathLib.display(filePath)}: {label} files are not supported by Umbilical yet`)
			end
			result = middleware(context, filePath, name)
		end
	end
	if result and context.origins then
		(context.origins :: OriginMap).nodes[result] = {
			kind = "file",
			context = context,
			filePath = filePath,
		}
	end
	return result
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
		if context.origins then
			(context.origins :: OriginMap).pendingOptionalPaths[string.lower(
				pathLib.join(project.folder, node.path.path)
			)] =
				true
		end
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
		result.refId = fromPath.refId
		result.instance = fromPath.instance
	end

	for _, child in node.children do
		local childSnapshot = snapshotNode(context, project, child.name, child.node, className)
		if childSnapshot then
			table.insert(result.children, childSnapshot)
		end
	end

	if context.sourcemapOnly then
		-- Values are not resolved for a sourcemap, but the warnings stay the same as in a build.
		for _, propName in { "Name", "Parent" } do
			if node.properties[propName] ~= nil then
				stdio.ewrite(
					`warning: {origin}: {name}.$properties: {propName} cannot be set in $properties, ignored\n`
				)
			end
		end
	else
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
				stdio.ewrite(`warning: {where}: {propName} cannot be set in $properties, ignored\n`)
				continue
			end
			result.properties[propName] = value
		end
		if node.attributes and next(node.attributes) ~= nil then
			setAttributes(result, node.attributes, `{origin}: {name}.$attributes`)
		end
	end

	if node.ignoreUnknownInstances ~= nil then
		result.ignoreUnknownInstances = node.ignoreUnknownInstances
	elseif node.path == nil then
		result.ignoreUnknownInstances = true
	end
	if node.id ~= nil then
		result.refId = node.id
	end
	if context.origins then
		(context.origins :: OriginMap).nodes[result] = {
			kind = "projectNode",
			context = context,
			project = project,
			projectNode = node,
			nodeName = name,
			parentClass = parentClass,
		}
	end
	return result
end

-- project.rs, snapshot_project: nested projects replace sync rules, add ignore globs and choose legacy scripts.
snapshotProjectFile = function(
	context: Context,
	filePath: string,
	name: string?
): (Snapshot?, projectLib.Project)
	if context.origins then
		(context.origins :: OriginMap).projectFiles[string.lower(filePath)] = true
	end
	local project = projectLib.load(filePath, name)
	local syncRules: { common.SyncRule } = {}
	for _, rule in project.syncRules do
		table.insert(syncRules, {
			include = rule.include,
			exclude = rule.exclude,
			use = rule.use,
			suffix = rule.suffix,
			base = project.folder,
		})
	end
	local inner: Context = {
		ignoreRules = table.clone(context.ignoreRules),
		syncRules = syncRules,
		emitLegacyScripts = if project.emitLegacyScripts == nil then true else project.emitLegacyScripts,
		vfs = context.vfs,
		sourcemapOnly = context.sourcemapOnly,
		origins = context.origins,
	}
	for _, pattern in project.globIgnorePaths do
		table.insert(inner.ignoreRules, { glob = pattern, base = project.folder })
	end
	-- A tree that resolves to nothing (an optional $path that does not exist) makes no instance (project.rs).
	local result = snapshotNode(inner, project, project.name, project.tree, nil)
	if result then
		table.insert(result.relevantPaths, filePath)
	end
	return result, project
end

-- The snapshot of a whole project, from the absolute path of its project file.
function snapshot.fromProject(
	projectPath: string,
	files: vfsLib.Vfs?,
	options: Options?
): (Snapshot, projectLib.Project, OriginMap?)
	local origins: OriginMap? = if options and options.trackOrigins
		then { nodes = {}, projectFiles = {}, pendingOptionalPaths = {} }
		else nil
	local context: Context = {
		ignoreRules = {},
		syncRules = {},
		emitLegacyScripts = true,
		vfs = files or vfsLib.new(),
		sourcemapOnly = if options then options.sourcemapOnly else nil,
		origins = origins,
	}
	local root, project = snapshotProjectFile(context, projectPath, nil)
	if not root then
		return fail(`{pathLib.display(projectPath)}: the project tree is empty`)
	end
	return root, project, origins
end

function snapshot.isIgnored(context: Context, filePath: string): boolean
	return isIgnored(context, filePath)
end

function snapshot.snapshotPathWithContext(context: Context, target: string): Snapshot?
	return snapshotPath(context, target)
end

function snapshot.snapshotNodeWithContext(
	context: Context,
	project: projectLib.Project,
	name: string,
	node: projectLib.ProjectNode,
	parentClass: string?
): Snapshot?
	return snapshotNode(context, project, name, node, parentClass)
end

function snapshot.needsPivotMigration(className: string): boolean
	return PIVOT_CLASSES[className] == true
end

export type RefLookup = {
	idToNode: { [string]: Snapshot },
	duplicates: { [string]: boolean },
	origToNode: { [any]: Snapshot },
	attrsCache: { [Snapshot]: { [string]: any } }?,
}

local db = roblox.getReflectionDatabase()
local refPropertiesCache: { [string]: { string } } = {}

function snapshot.refPropertiesOf(className: string): { string }
	local cached = refPropertiesCache[className]
	if cached then
		return cached
	end
	local list: { string } = {}
	local current: string? = className
	while current do
		local class = db:GetClass(current)
		if not class then
			break
		end
		for propName, prop in class.Properties do
			if prop.Datatype == "Ref" and propName ~= "Parent" then
				table.insert(list, propName)
			end
		end
		current = class.Superclass
	end
	table.sort(list)
	refPropertiesCache[className] = list
	return list
end

function snapshot.effectiveAttributes(node: Snapshot): { [string]: any }?
	local attrs = node.properties[values.ATTRIBUTES]
	if attrs ~= nil then
		return if type(attrs) == "table" then attrs else nil
	end
	if node.instance then
		local inst = node.instance :: roblox.Instance
		local ok, instAttrs = pcall(inst.GetAttributes, inst)
		if ok and type(instAttrs) == "table" and next(instAttrs) ~= nil then
			return instAttrs
		end
	end
	return nil
end

local function collectRefNode(node: Snapshot, lookup: RefLookup)
	if node.instance then
		lookup.origToNode[node.instance] = node
	end
	local id = node.refId
	local attrs = snapshot.effectiveAttributes(node)
	if attrs then
		if lookup.attrsCache then
			lookup.attrsCache[node] = attrs
		end
		if attrs.Rojo_Id ~= nil then
			if type(attrs.Rojo_Id) == "string" and utf8.len(attrs.Rojo_Id) ~= nil then
				id = attrs.Rojo_Id
			end
		end
	end
	if id ~= nil then
		if lookup.duplicates[id] then
			-- Already marked as duplicate; keep excluded from idToNode.
		elseif lookup.idToNode[id] ~= nil then
			lookup.idToNode[id] = nil
			lookup.duplicates[id] = true
		else
			lookup.idToNode[id] = node
		end
	end
	for _, child in node.children do
		collectRefNode(child, lookup)
	end
end

function snapshot.refLookup(root: Snapshot): RefLookup
	local lookup: RefLookup = {
		idToNode = {},
		duplicates = {},
		origToNode = {},
		attrsCache = {},
	}
	collectRefNode(root, lookup)
	return lookup
end

function snapshot.targetRefs(node: Snapshot, lookup: RefLookup): { [string]: Snapshot }
	local out: { [string]: Snapshot } = {}
	local attrs: { [string]: any }? = if lookup.attrsCache
		then lookup.attrsCache[node]
		else snapshot.effectiveAttributes(node)
	if not attrs then
		return out
	end
	for attrName, attrValue in attrs do
		if string.sub(attrName, 1, 12) == "Rojo_Target_" then
			local propName = string.sub(attrName, 13)
			if propName ~= "" and type(attrValue) == "string" and utf8.len(attrValue) ~= nil then
				local target = lookup.idToNode[attrValue]
				if target then
					out[propName] = target
				end
			end
		end
	end
	return out
end

function snapshot.count(root: Snapshot): number
	local total = 1
	for _, child in root.children do
		total += snapshot.count(child)
	end
	return total
end

return snapshot
