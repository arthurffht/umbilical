--!strict
-- Rojo-compatible project files (`*.project.json`, JSONC allowed): reading and validation.

local fs = require("@lune/fs")

local glob = require("./glob")
local jsonc = require("./jsonc")
local pathLib = require("./path")

local project = {}

export type PathNode = {
	path: string,
	optional: boolean,
}

export type ProjectNode = {
	className: string?,
	path: PathNode?,
	properties: { [string]: any },
	attributes: { [string]: any }?,
	ignoreUnknownInstances: boolean?,
	-- Sorted by name (Rojo keeps children in a BTreeMap).
	children: { { name: string, node: ProjectNode } },
}

export type Project = {
	name: string,
	tree: ProjectNode,
	-- Absolute path of the project file and of its folder.
	filePath: string,
	folder: string,
	servePort: number?,
	servePlaceIds: { number }?,
	blockedPlaceIds: { number }?,
	placeId: number?,
	gameId: number?,
	serveAddress: string?,
	emitLegacyScripts: boolean?,
	globIgnorePaths: { glob.Glob },
}

project.DEFAULT_NAMES = { "default.project.json", "default.project.jsonc" }

local TOP_LEVEL_KEYS = {
	["$schema"] = true,
	name = true,
	tree = true,
	servePort = true,
	servePlaceIds = true,
	blockedPlaceIds = true,
	placeId = true,
	gameId = true,
	serveAddress = true,
	serveAllowedHosts = true,
	emitLegacyScripts = true,
	globIgnorePaths = true,
	syncbackRules = true,
	syncRules = true,
}

local NODE_KEYS = {
	["$className"] = true,
	["$path"] = true,
	["$properties"] = true,
	["$attributes"] = true,
	["$ignoreUnknownInstances"] = true,
	["$id"] = true,
}

function project.isProjectFile(filePath: string): boolean
	local name = pathLib.fileName(filePath)
	return string.sub(name, -13) == ".project.json" or string.sub(name, -14) == ".project.jsonc"
end

local function expect(condition: any, label: string, message: string)
	if not condition then
		error(`{label}: {message}`, 0)
	end
end

local function optionalNumbers(value: any, label: string, key: string): { number }?
	if value == nil then
		return nil
	end
	expect(type(value) == "table", label, `{key} must be an array of numbers`)
	for _, n in value do
		expect(type(n) == "number", label, `{key} must be an array of numbers`)
	end
	return value
end

local function parseNode(raw: any, label: string, where: string): ProjectNode
	expect(type(raw) == "table", label, `{where} must be an object`)
	local node: ProjectNode = {
		className = nil,
		path = nil,
		properties = {},
		attributes = nil,
		ignoreUnknownInstances = nil,
		children = {},
	}
	for key, value in raw do
		expect(type(key) == "string", label, `{where} must be an object`)
		if string.sub(key, 1, 1) == "$" then
			expect(NODE_KEYS[key], label, `{where}: unknown key {key}`)
		end
	end

	local className = raw["$className"]
	expect(className == nil or type(className) == "string", label, `{where}.$className must be a string`)
	node.className = className

	local pathValue = raw["$path"]
	if type(pathValue) == "string" then
		node.path = { path = pathValue, optional = false }
	elseif type(pathValue) == "table" and type(pathValue.optional) == "string" then
		node.path = { path = pathValue.optional, optional = true }
	else
		expect(pathValue == nil, label, `{where}.$path must be a string or {"{"} "optional": "<path>" {"}"}`)
	end

	local properties = raw["$properties"]
	expect(properties == nil or type(properties) == "table", label, `{where}.$properties must be an object`)
	node.properties = properties or {}

	local attributes = raw["$attributes"]
	expect(attributes == nil or type(attributes) == "table", label, `{where}.$attributes must be an object`)
	node.attributes = attributes

	local ignore = raw["$ignoreUnknownInstances"]
	expect(
		ignore == nil or type(ignore) == "boolean",
		label,
		`{where}.$ignoreUnknownInstances must be a boolean`
	)
	node.ignoreUnknownInstances = ignore

	local names: { string } = {}
	for key in raw do
		if string.sub(key, 1, 1) ~= "$" then
			table.insert(names, key)
		end
	end
	table.sort(names)
	for _, name in names do
		table.insert(node.children, { name = name, node = parseNode(raw[name], label, `{where}.{name}`) })
	end
	return node
end

-- Reads a project file. `fallbackName` names a project without `name` (Rojo: the instance name of a nested
-- project); `default.project.json` takes its folder's name.
function project.load(filePath: string, fallbackName: string?): Project
	local label = pathLib.display(filePath)
	if not fs.isFile(filePath) then
		error(`{label}: project file not found`, 0)
	end
	local raw = jsonc.readFile(filePath)
	expect(type(raw) == "table", label, "a project must be a JSON object")
	for key in raw do
		expect(TOP_LEVEL_KEYS[key], label, `unknown field {key}`)
	end
	if raw.syncRules ~= nil and next(raw.syncRules) ~= nil then
		error(`{label}: syncRules are not supported by Umbilical yet`, 0)
	end

	local folder = pathLib.parent(filePath)
	local fileName = pathLib.fileName(filePath)
	local name = raw.name
	expect(name == nil or type(name) == "string", label, "name must be a string")
	if name == nil then
		if table.find(project.DEFAULT_NAMES, fileName) then
			name = pathLib.fileName(folder)
		elseif fallbackName then
			name = fallbackName
		else
			name = string.match(fileName, "^(.*)%.project%.jsonc?$")
		end
	end

	expect(raw.tree ~= nil, label, "missing field tree")
	local globs: { glob.Glob } = {}
	if raw.globIgnorePaths ~= nil then
		expect(type(raw.globIgnorePaths) == "table", label, "globIgnorePaths must be an array of strings")
		for _, pattern in raw.globIgnorePaths do
			expect(type(pattern) == "string", label, "globIgnorePaths must be an array of strings")
			table.insert(globs, glob.new(pattern))
		end
	end
	expect(
		raw.emitLegacyScripts == nil or type(raw.emitLegacyScripts) == "boolean",
		label,
		"emitLegacyScripts must be a boolean"
	)
	expect(raw.servePort == nil or type(raw.servePort) == "number", label, "servePort must be a number")
	expect(raw.placeId == nil or type(raw.placeId) == "number", label, "placeId must be a number")
	expect(raw.gameId == nil or type(raw.gameId) == "number", label, "gameId must be a number")
	expect(
		raw.serveAddress == nil or type(raw.serveAddress) == "string",
		label,
		"serveAddress must be a string"
	)

	return {
		name = name :: string,
		tree = parseNode(raw.tree, label, "tree"),
		filePath = filePath,
		folder = folder,
		servePort = raw.servePort,
		servePlaceIds = optionalNumbers(raw.servePlaceIds, label, "servePlaceIds"),
		blockedPlaceIds = optionalNumbers(raw.blockedPlaceIds, label, "blockedPlaceIds"),
		placeId = raw.placeId,
		gameId = raw.gameId,
		serveAddress = raw.serveAddress,
		emitLegacyScripts = raw.emitLegacyScripts,
		globIgnorePaths = globs,
	}
end

-- The project file for a command-line argument: a project file, or a folder with default.project.json.
function project.locate(argument: string?): string
	local target = pathLib.absolute(argument or ".")
	if fs.isFile(target) then
		return target
	elseif fs.isDir(target) then
		for _, name in project.DEFAULT_NAMES do
			local candidate = pathLib.join(target, name)
			if fs.isFile(candidate) then
				return candidate
			end
		end
		error(`no default.project.json in {pathLib.display(target)}`, 0)
	end
	error(`project not found: {argument or "."}`, 0)
end

return project
