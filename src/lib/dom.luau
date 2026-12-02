--!strict
-- Snapshot to Roblox instances (Lune's @lune/roblox), and to place or model files.

local roblox = require("@lune/roblox")

local attributes = require("./attributes")
local snapshotLib = require("./snapshot")
local values = require("./values")

type Snapshot = snapshotLib.Snapshot

local dom = {}

local xmlEnumOk: { [string]: boolean } = {}

local function needsExactFloat(n: number): boolean
	return math.floor(n * 65536 + 0.5) / 65536 ~= n
end

local function isXmlSupportedEnum(className: string, propName: string, value: any): boolean
	local key = className .. "\0" .. propName
	local cached = xmlEnumOk[key]
	if cached ~= nil then
		return cached
	end
	local ok = pcall(function()
		local probe = roblox.Instance.new(className) :: any
		probe[propName] = value
		roblox.serializeModel({ probe }, true)
	end)
	xmlEnumOk[key] = ok
	return ok
end

local function fmtNum(n: number): string
	return string.format("%.17g", n)
end

-- Lune's Instance setter quantizes Vector3/CFrame floats to 1/65536 and stores EnumItem in a way rbx_xml
-- rejects for newer enums (e.g. GuiObject.InputSink). Passing those properties through XML keeps exact f32s
-- and Enum tokens.
local function xmlProp(className: string, propName: string, value: any): string?
	local kind = typeof(value)
	if kind == "Vector3" then
		if needsExactFloat(value.X) or needsExactFloat(value.Y) or needsExactFloat(value.Z) then
			return `<Vector3 name="{propName}"><X>{fmtNum(value.X)}</X><Y>{fmtNum(value.Y)}</Y><Z>{fmtNum(
				value.Z
			)}</Z></Vector3>`
		end
	elseif kind == "CFrame" then
		local c = { value:GetComponents() }
		local exact = false
		for _, comp in c do
			if needsExactFloat(comp) then
				exact = true
				break
			end
		end
		if exact then
			local inner =
				`<X>{fmtNum(c[1])}</X><Y>{fmtNum(c[2])}</Y><Z>{fmtNum(c[3])}</Z><R00>{fmtNum(c[4])}</R00><R01>{fmtNum(
					c[5]
				)}</R01><R02>{fmtNum(c[6])}</R02><R10>{fmtNum(c[7])}</R10><R11>{fmtNum(c[8])}</R11><R12>{fmtNum(
					c[9]
				)}</R12><R20>{fmtNum(c[10])}</R20><R21>{fmtNum(c[11])}</R21><R22>{fmtNum(c[12])}</R22>`
			if values.datatype(className, propName) == "OptionalCFrame" then
				return `<OptionalCoordinateFrame name="{propName}"><CFrame>{inner}</CFrame></OptionalCoordinateFrame>`
			end
			return `<CoordinateFrame name="{propName}">{inner}</CoordinateFrame>`
		end
	elseif kind == "EnumItem" and not isXmlSupportedEnum(className, propName, value) then
		return `<token name="{propName}">{value.Value}</token>`
	end
	return nil
end

local function fail(message: string): never
	error(message, 0)
end

local function apply(
	instance: roblox.Instance,
	node: Snapshot,
	where: string,
	skipProps: { [string]: boolean }?
)
	local target = instance :: any
	if snapshotLib.needsPivotMigration(node.className) and node.properties.NeedsPivotMigration == nil then
		if not node.instance or target.NeedsPivotMigration ~= true then
			target.NeedsPivotMigration = false
		end
	end
	local names: { string } = {}
	for name in node.properties do
		if not (skipProps and skipProps[name]) then
			table.insert(names, name)
		end
	end
	table.sort(names)
	for _, name in names do
		local value = node.properties[name]
		if name == "ClassName" and value == node.className then
			continue
		end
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
	local nodeToInstance: { [Snapshot]: roblox.Instance } = {}
	local orderedNodes: { { node: Snapshot, instance: roblox.Instance, where: string } } = {}

	local function instantiate(node: Snapshot, parent: roblox.Instance?, where: string): roblox.Instance
		local instance: roblox.Instance
		local skipProps: { [string]: boolean }? = nil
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
			local xmlParts: { string } = {}
			for propName, value in node.properties do
				local xml = xmlProp(node.className, propName, value)
				if xml then
					table.insert(xmlParts, xml)
					if not skipProps then
						skipProps = {}
					end
					(skipProps :: { [string]: boolean })[propName] = true
				end
			end
			if #xmlParts > 0 then
				local doc =
					`<roblox version="4"><Item class="{node.className}" referent="0"><Properties><string name="Name">x</string>{table.concat(
						xmlParts
					)}</Properties></Item></roblox>`
				local ok, decoded = pcall(roblox.deserializeModel, doc)
				if not ok or #decoded ~= 1 then
					fail(`{where}: cannot create an instance of class {node.className}: {decoded}`)
				end
				instance = decoded[1]
			else
				local ok, result = pcall(roblox.Instance.new, node.className)
				if not ok then
					fail(`{where}: cannot create an instance of class {node.className}: {result}`)
				end
				instance = result
			end
		end
		nodeToInstance[node] = instance
		table.insert(orderedNodes, { node = node, instance = instance, where = where })
		instance.Name = node.name
		apply(instance, node, where, skipProps)
		for _, child in node.children do
			local childInstance = instantiate(child, instance, `{where}.{child.name}`)
			childInstance.Parent = instance
		end
		return instance
	end

	local result = instantiate(root, nil, root.name)
	-- Cloning individual nodes does not remap internal Refs; rebuild them once the whole tree exists.
	for _, entry in clonedNodes do
		for _, propName in snapshotLib.refPropertiesOf(entry.orig.ClassName) do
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
	-- Resolve Rojo_Target_<Prop> attributes once every instance in the tree exists (patch_apply.rs).
	local lookup = snapshotLib.refLookup(root)
	for _, entry in orderedNodes do
		local refs = snapshotLib.targetRefs(entry.node, lookup)
		local propNames: { string } = {}
		for propName in refs do
			table.insert(propNames, propName)
		end
		table.sort(propNames)
		for _, propName in propNames do
			local targetInstance = nodeToInstance[refs[propName]]
			if targetInstance then
				local ok, err = pcall(function()
					(entry.instance :: any)[propName] = targetInstance
				end)
				if not ok then
					fail(`{entry.where}: cannot set {entry.node.className}.{propName}: {err}`)
				end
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
