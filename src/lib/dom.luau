--!strict
-- Snapshot to Roblox instances (Lune's @lune/roblox), and to place or model files.

local roblox = require("@lune/roblox")

local attributes = require("./attributes")
local snapshotLib = require("./snapshot")
local values = require("./values")

type Snapshot = snapshotLib.Snapshot

local dom = {}

local db = roblox.getReflectionDatabase()
local refPropertiesCache: { [string]: { string } } = {}

local function refPropertiesOf(className: string): { string }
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

local function fail(message: string): never
	error(message, 0)
end

local function apply(instance: roblox.Instance, node: Snapshot, where: string)
	local target = instance :: any
	if snapshotLib.needsPivotMigration(node.className) and node.properties.NeedsPivotMigration == nil then
		if not node.instance or target.NeedsPivotMigration ~= true then
			target.NeedsPivotMigration = false
		end
	end
	local names: { string } = {}
	for name in node.properties do
		table.insert(names, name)
	end
	table.sort(names)
	for _, name in names do
		local value = node.properties[name]
		local ok, err = pcall(function()
			if name == values.ATTRIBUTES then
				target.AttributesSerialize = attributes.encode(value)
			elseif name == values.TAGS then
				for _, tag in value do
					instance:AddTag(tag)
				end
			else
				target[name] = value
			end
		end)
		if not ok then
			fail(`{where}: cannot set {node.className}.{name}: {err}`)
		end
	end
end

function dom.instantiate(root: Snapshot): roblox.Instance
	local refMap: { [roblox.Instance]: roblox.Instance } = {}
	local clonedNodes: { { orig: roblox.Instance, clone: roblox.Instance, node: Snapshot } } = {}

	local function instantiate(node: Snapshot, parent: roblox.Instance?, where: string): roblox.Instance
		local instance: roblox.Instance
		if parent and parent.ClassName == "DataModel" and values.isService(node.className) then
			instance = (parent :: any):GetService(node.className)
		elseif node.instance and (node.instance :: roblox.Instance).ClassName == node.className then
			-- Clone without children so snapshot.children controls hierarchy while keeping every file property.
			local orig = node.instance :: roblox.Instance
			local cloned = orig:Clone()
			for _, child in cloned:GetChildren() do
				child:Destroy()
			end
			instance = cloned
			refMap[orig] = cloned
			table.insert(clonedNodes, { orig = orig, clone = cloned, node = node })
		else
			local ok, result = pcall(roblox.Instance.new, node.className)
			if not ok then
				fail(`{where}: cannot create an instance of class {node.className}: {result}`)
			end
			instance = result
		end
		instance.Name = node.name
		apply(instance, node, where)
		for _, child in node.children do
			local childInstance = instantiate(child, instance, `{where}.{child.name}`)
			childInstance.Parent = instance
		end
		return instance
	end

	local result = instantiate(root, nil, root.name)
	-- Cloning individual nodes does not remap internal Refs; rebuild them once the whole tree exists.
	for _, entry in clonedNodes do
		for _, propName in refPropertiesOf(entry.orig.ClassName) do
			if entry.node.properties[propName] ~= nil then
				continue
			end
			local ok, value = pcall(function()
				return (entry.orig :: any)[propName]
			end)
			local kind = if ok then typeof(value) else ""
			if kind == "Instance" then
				local mapped = refMap[value]
				pcall(function()
					(entry.clone :: any)[propName] = mapped
				end)
			end
		end
	end
	return result
end

export type OutputKind = "rbxl" | "rbxlx" | "rbxm" | "rbxmx"

function dom.outputKind(filePath: string): OutputKind?
	local extension = string.lower(string.match(filePath, "%.([^./]+)$") or "")
	if extension == "rbxl" or extension == "rbxlx" or extension == "rbxm" or extension == "rbxmx" then
		return extension :: OutputKind
	end
	return nil
end

-- A place file needs a DataModel root; a model file holds the root instance and its descendants.
function dom.serialize(root: Snapshot, kind: OutputKind): string
	local xml = kind == "rbxlx" or kind == "rbxmx"
	local isPlace = kind == "rbxl" or kind == "rbxlx"
	if isPlace and root.className ~= "DataModel" then
		fail(`a place file needs a project whose tree is a DataModel (this one is a {root.className})`)
	elseif not isPlace and root.className == "DataModel" then
		fail("this project's tree is a DataModel: build a place file (.rbxl or .rbxlx)")
	end
	local instance = dom.instantiate(root)
	if isPlace then
		return roblox.serializePlace(instance :: any, xml)
	end
	return roblox.serializeModel({ instance }, xml)
end

return dom
