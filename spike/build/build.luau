--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")

type JsonObject = { [string]: any }

type SourcemapNode = {
	name: string,
	className: string,
	filePaths: { string }?,
	children: { SourcemapNode }?,
}

local robloxAny = roblox :: any
local db = roblox.getReflectionDatabase()

local IMPLICIT_STARTER_PLAYER_CLASSES: { [string]: string } = {
	StarterPlayerScripts = "StarterPlayerScripts",
	StarterCharacterScripts = "StarterCharacterScripts",
}

local function fail(message: string): never
	stdioError(message)
	return process.exit(1)
end

-- Declared separately so typechecking stays strict without importing @lune/stdio unnecessarily.
function stdioError(message: string)
	print("ERROR: " .. message)
end

local function normalizePath(path: string): string
	local normalized = string.gsub(path, "\\", "/")
	normalized = string.gsub(normalized, "/+", "/")
	if #normalized > 1 and string.sub(normalized, -1) == "/" then
		normalized = string.sub(normalized, 1, -2)
	end
	return normalized
end

local function splitDirAndBase(path: string): (string, string)
	local norm = normalizePath(path)
	local dir, base = string.match(norm, "^(.*)/([^/]+)$")
	if dir and base then
		if dir == "" then
			dir = "/"
		end
		return dir, base
	end
	return ".", norm
end

local function joinPath(base: string, rel: string): string
	local normRel = normalizePath(rel)
	if string.sub(normRel, 1, 2) == "./" then
		normRel = string.sub(normRel, 3)
	end
	if base == "" or base == "." then
		return normRel
	end
	local normBase = normalizePath(base)
	if normBase == "/" then
		return "/" .. normRel
	end
	return normBase .. "/" .. normRel
end

local function ensureParentDir(filePath: string)
	local dir = splitDirAndBase(filePath)
	if dir ~= "." and dir ~= "/" and not fs.isDir(dir) then
		fs.writeDir(dir)
	end
end

local function findPropertyDatatype(className: string, propName: string): string?
	local current: string? = className
	while current do
		local cls = db:GetClass(current)
		if not cls then
			break
		end
		local prop = cls.Properties[propName]
		if prop then
			return prop.Datatype
		end
		current = cls.Superclass
	end
	return nil
end

local function convertPropertyValue(className: string, propName: string, rawValue: any): any
	local datatype = findPropertyDatatype(className, propName)
	if not datatype then
		error(`Unknown property '{propName}' on class '{className}'`)
	end

	if datatype == "Bool" then
		if type(rawValue) ~= "boolean" then
			error(`Expected boolean for {className}.{propName}, got {type(rawValue)}`)
		end
		return rawValue
	elseif datatype == "Float32" or datatype == "Float64" or datatype == "Int32" or datatype == "Int64" then
		if type(rawValue) ~= "number" then
			error(`Expected number for {className}.{propName}, got {type(rawValue)}`)
		end
		return rawValue
	elseif datatype == "String" then
		if type(rawValue) ~= "string" then
			error(`Expected string for {className}.{propName}, got {type(rawValue)}`)
		end
		return rawValue
	elseif datatype == "Vector3" then
		if type(rawValue) ~= "table" or #rawValue ~= 3 then
			error(`Expected [x, y, z] array for {className}.{propName}`)
		end
		return robloxAny.Vector3.new(rawValue[1], rawValue[2], rawValue[3])
	elseif datatype == "Color3" or datatype == "Color3uint8" then
		if type(rawValue) ~= "table" or #rawValue ~= 3 then
			error(`Expected [r, g, b] array for {className}.{propName}`)
		end
		return robloxAny.Color3.new(rawValue[1], rawValue[2], rawValue[3])
	elseif string.sub(datatype, 1, 5) == "Enum." then
		local enumName = string.sub(datatype, 6)
		local enumObj = robloxAny.Enum[enumName]
		if not enumObj then
			error(`Unknown enum '{enumName}' for {className}.{propName}`)
		end
		if type(rawValue) == "string" then
			local item = enumObj[rawValue]
			if item == nil then
				error(`Unknown enum item '{rawValue}' in Enum.{enumName}`)
			end
			return item
		elseif type(rawValue) == "number" then
			local dbEnum = db:GetEnum(enumName)
			if dbEnum then
				for itemName, itemVal in dbEnum.Items do
					if itemVal == rawValue then
						return enumObj[itemName]
					end
				end
			end
			error(`Unknown numeric enum value {rawValue} in Enum.{enumName}`)
		else
			error(`Expected string or number for enum {className}.{propName}, got {type(rawValue)}`)
		end
	else
		error(`Unsupported datatype '{datatype}' for {className}.{propName}`)
	end
end

local function applyProperties(instance: roblox.Instance, properties: JsonObject?)
	if not properties then
		return
	end
	for propName, rawValue in properties do
		local converted = convertPropertyValue(instance.ClassName, propName, rawValue)
		local ok, err = pcall(function()
			(instance :: any)[propName] = converted
		end)
		if not ok then
			error(`Failed to set {instance.ClassName}.{propName}: {err}`)
		end
	end
end

local function classifyScriptFile(fileName: string): (string?, string?)
	local serverStem = string.match(fileName, "^(.+)%.server%.luau$")
	if serverStem then
		return "Script", serverStem
	end
	local clientStem = string.match(fileName, "^(.+)%.client%.luau$")
	if clientStem then
		return "LocalScript", clientStem
	end
	local moduleStem = string.match(fileName, "^(.+)%.luau$")
	if moduleStem then
		return "ModuleScript", moduleStem
	end
	return nil, nil
end

local function createScriptFromFile(className: string, instanceName: string, fsPath: string): roblox.Instance
	local inst = roblox.Instance.new(className)
	inst.Name = instanceName
	local source = fs.readFile(fsPath)
	local instAny = inst :: any
	instAny.Source = source
	if className == "Script" then
		instAny.RunContext = robloxAny.Enum.RunContext.Legacy
	end
	return inst
end

local function sortSourcemapChildren(children: { SourcemapNode }): { SourcemapNode }?
	if #children == 0 then
		return nil
	end
	table.sort(children, function(a: SourcemapNode, b: SourcemapNode): boolean
		return a.name < b.name
	end)
	return children
end

local function populateFromDirectory(
	parentInst: roblox.Instance,
	dirFsPath: string,
	dirRelPath: string,
	childSourcemaps: { [string]: SourcemapNode }
)
	local entries = fs.readDir(dirFsPath)
	table.sort(entries)
	for _, entry in entries do
		local entryFsPath = joinPath(dirFsPath, entry)
		local entryRelPath = joinPath(dirRelPath, entry)
		if fs.isDir(entryFsPath) then
			local folder = roblox.Instance.new("Folder")
			folder.Name = entry
			folder.Parent = parentInst
			local nestedChildren: { [string]: SourcemapNode } = {}
			populateFromDirectory(folder, entryFsPath, entryRelPath, nestedChildren)
			local childList: { SourcemapNode } = {}
			for _, node in nestedChildren do
				table.insert(childList, node)
			end
			childSourcemaps[entry] = {
				name = entry,
				className = "Folder",
				children = sortSourcemapChildren(childList),
			}
		elseif fs.isFile(entryFsPath) then
			local scriptClass, scriptName = classifyScriptFile(entry)
			if scriptClass and scriptName then
				local scriptInst = createScriptFromFile(scriptClass, scriptName, entryFsPath)
				scriptInst.Parent = parentInst
				childSourcemaps[scriptName] = {
					name = scriptName,
					className = scriptClass,
					filePaths = { entryRelPath },
				}
			end
		end
	end
end

local function buildTreeNode(
	nodeName: string,
	nodeSpec: JsonObject,
	projectDir: string,
	existingInstance: roblox.Instance?,
	parentClassName: string?,
	overrideFilePaths: { string }?
): (roblox.Instance, SourcemapNode)
	local pathValue = nodeSpec["$path"]
	local explicitClassName = nodeSpec["$className"]
	local instance: roblox.Instance
	local filePaths: { string }? = overrideFilePaths
	local childSourcemaps: { [string]: SourcemapNode } = {}

	if existingInstance then
		instance = existingInstance
	elseif type(pathValue) == "string" then
		local fsPath = joinPath(projectDir, pathValue)
		local relPath = normalizePath(pathValue)
		if string.sub(relPath, 1, 2) == "./" then
			relPath = string.sub(relPath, 3)
		end
		if fs.isDir(fsPath) then
			local className = if type(explicitClassName) == "string" then explicitClassName else "Folder"
			instance = roblox.Instance.new(className)
			instance.Name = nodeName
		elseif fs.isFile(fsPath) then
			local _, fileBase = splitDirAndBase(fsPath)
			local scriptClass = classifyScriptFile(fileBase)
			if not scriptClass then
				error(`Unsupported file type at '$path': {fsPath}`)
			end
			local className = if type(explicitClassName) == "string" then explicitClassName else scriptClass
			instance = createScriptFromFile(className, nodeName, fsPath)
			filePaths = { relPath }
		else
			error(`'$path' does not exist: {fsPath}`)
		end
	else
		local className = "Folder"
		if type(explicitClassName) == "string" then
			className = explicitClassName
		elseif parentClassName == "StarterPlayer" and IMPLICIT_STARTER_PLAYER_CLASSES[nodeName] then
			className = IMPLICIT_STARTER_PLAYER_CLASSES[nodeName]
		end
		instance = roblox.Instance.new(className)
		instance.Name = nodeName
	end

	-- Populate directory contents if $path points to a directory (including when existingInstance was provided).
	if type(pathValue) == "string" then
		local fsPath = joinPath(projectDir, pathValue)
		local relPath = normalizePath(pathValue)
		if string.sub(relPath, 1, 2) == "./" then
			relPath = string.sub(relPath, 3)
		end
		if fs.isDir(fsPath) then
			populateFromDirectory(instance, fsPath, relPath, childSourcemaps)
		elseif existingInstance and fs.isFile(fsPath) then
			local _, fileBase = splitDirAndBase(fsPath)
			local scriptClass = classifyScriptFile(fileBase)
			if not scriptClass then
				error(`Unsupported file type at '$path': {fsPath}`)
			end
			(instance :: any).Source = fs.readFile(fsPath)
			if not filePaths then
				filePaths = { relPath }
			end
		end
	end

	applyProperties(instance, nodeSpec["$properties"])

	local childKeys: { string } = {}
	for key in nodeSpec do
		if string.sub(key, 1, 1) ~= "$" then
			table.insert(childKeys, key)
		end
	end
	table.sort(childKeys)

	for _, childKey in childKeys do
		local childSpec = nodeSpec[childKey]
		if type(childSpec) ~= "table" then
			error(`Expected object for child '{childKey}' under '{nodeName}'`)
		end
		local existingChild = instance:FindFirstChild(childKey)
		local childInst, childSourcemap =
			buildTreeNode(childKey, childSpec, projectDir, existingChild, instance.ClassName, nil)
		if not existingChild then
			childInst.Parent = instance
		end
		childSourcemaps[childKey] = childSourcemap
	end

	local childList: { SourcemapNode } = {}
	for _, childNode in childSourcemaps do
		table.insert(childList, childNode)
	end

	local sourcemapNode: SourcemapNode = {
		name = nodeName,
		className = instance.ClassName,
		filePaths = filePaths,
		children = sortSourcemapChildren(childList),
	}

	return instance, sourcemapNode
end

local function parseArgs(args: { string }): (string, string, string?)
	local positional: { string } = {}
	local sourcemapPath: string? = nil
	local i = 1
	while i <= #args do
		local arg = args[i]
		if arg == "--sourcemap" then
			i += 1
			if i > #args then
				fail("Missing path after --sourcemap")
			end
			sourcemapPath = args[i]
		else
			table.insert(positional, arg)
		end
		i += 1
	end
	if #positional ~= 2 then
		fail(
			"Usage: lune run spike/build/build.luau <project.json> <output.rbxl|.rbxm> [--sourcemap <out.json>]"
		)
	end
	return positional[1], positional[2], sourcemapPath
end

local projectPathArg, outputPathArg, sourcemapPathArg = parseArgs(process.args)
local projectPath = normalizePath(projectPathArg)
if not fs.isFile(projectPath) then
	fail(`Project file not found: {projectPath}`)
end

local projectDir, projectBase = splitDirAndBase(projectPath)
local project = serde.decode("json", fs.readFile(projectPath)) :: JsonObject
local projectName = project.name
local tree = project.tree
if type(projectName) ~= "string" or type(tree) ~= "table" then
	fail("Project JSON must contain string 'name' and object 'tree'")
end

local rootClassName = tree["$className"]
local serialized: string
local rootSourcemap: SourcemapNode

if rootClassName == "DataModel" then
	local game = roblox.Instance.new("DataModel")
	applyProperties(game, tree["$properties"])

	local serviceKeys: { string } = {}
	for key in tree do
		if string.sub(key, 1, 1) ~= "$" then
			table.insert(serviceKeys, key)
		end
	end
	table.sort(serviceKeys)

	local childSourcemaps: { SourcemapNode } = {}
	for _, serviceName in serviceKeys do
		local serviceSpec = tree[serviceName]
		if type(serviceSpec) ~= "table" then
			fail(`Expected object for service '{serviceName}'`)
		end
		local serviceInst = game:GetService(serviceName)
		local _, childSourcemap =
			buildTreeNode(serviceName, serviceSpec, projectDir, serviceInst, "DataModel", nil)
		table.insert(childSourcemaps, childSourcemap)
	end

	rootSourcemap = {
		name = projectName,
		className = "DataModel",
		filePaths = { projectBase },
		children = sortSourcemapChildren(childSourcemaps),
	}
	serialized = roblox.serializePlace(game)
else
	local rootInstance, sourcemapNode =
		buildTreeNode(projectName, tree, projectDir, nil, nil, { projectBase })
	rootSourcemap = sourcemapNode
	serialized = roblox.serializeModel({ rootInstance })
end

local outputPath = normalizePath(outputPathArg)
ensureParentDir(outputPath)
fs.writeFile(outputPath, serialized)

if sourcemapPathArg then
	local sourcemapPath = normalizePath(sourcemapPathArg)
	ensureParentDir(sourcemapPath)
	fs.writeFile(sourcemapPath, serde.encode("json", rootSourcemap, false))
end
