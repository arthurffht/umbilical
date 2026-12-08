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

-- A Lune error without its stack trace.
local function errorText(err: any): string
	local text = tostring(err)
	local cut = string.find(text, "\n", 1, true)
	return if cut then string.sub(text, 1, cut - 1) else text
end

-- An instance of a class Lune's reflection database does not know, such as one Roblox added after it: Rojo writes
-- such classes as they are, and Lune's XML reader accepts them.
local function newUnknownClass(className: string): roblox.Instance
	if not string.match(className, "^[%a_][%w_]*$") then
		error(`'{className}' is not a valid class name`, 0)
	end
	local doc =
		`<roblox version="4"><Item class="{className}" referent="0"><Properties><string name="Name">x</string></Properties></Item></roblox>`
	return roblox.deserializeModel(doc)[1]
end

local function setProp(target: any, name: string, value: any): any
	target[name] = value
	return nil
end

local function getProp(target: any, name: string): any
	return target[name]
end

local function addTag(instance: roblox.Instance, tag: string): any
	instance:AddTag(tag)
	return nil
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
	if next(node.properties) == nil then
		return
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
		local ok, err: any
		if name == values.ATTRIBUTES then
			ok, err = pcall(setProp, target, "AttributesSerialize", attributes.encode(value))
		elseif name == values.TAGS then
			ok = true
			for _, tag in value do
				local tagOk, tagErr = pcall(addTag, instance, tag)
				if not tagOk then
					ok = false
					err = tagErr
					break
				end
			end
		else
			ok, err = pcall(setProp, target, name, value)
		end
		if not ok then
			fail(`{where}: cannot set {node.className}.{name}: {err}`)
		end
	end
end

local function mapClonedSubtree(
	orig: roblox.Instance,
	cloned: roblox.Instance,
	origToCloned: { [roblox.Instance]: roblox.Instance },
	refMap: { [roblox.Instance]: roblox.Instance }
)
	origToCloned[orig] = cloned
	refMap[orig] = cloned
	local origChildren = orig:GetChildren()
	local clonedChildren = cloned:GetChildren()
	for i = 1, #origChildren do
		mapClonedSubtree(origChildren[i], clonedChildren[i], origToCloned, refMap)
	end
end

local function childrenMatchOrig(node: Snapshot, orig: roblox.Instance): boolean
	local origChildren = orig:GetChildren()
	if #node.children ~= #origChildren then
		return false
	end
	for i = 1, #origChildren do
		local child = node.children[i]
		local origChild = origChildren[i]
		if child.instance ~= origChild or child.className ~= origChild.ClassName then
			return false
		end
	end
	return true
end

export type InstantiateOptions = {
	consumeInstances: boolean?,
}

function dom.instantiate(root: Snapshot, options: InstantiateOptions?): roblox.Instance
	local consumeInstances = options ~= nil and options.consumeInstances == true
	local refMap: { [roblox.Instance]: roblox.Instance } = {}
	local origToCloned: { [roblox.Instance]: roblox.Instance } = {}
	local clonedNodes: { { orig: roblox.Instance, clone: roblox.Instance, node: Snapshot } } = {}
	local nodeToInstance: { [Snapshot]: roblox.Instance } = {}
	local orderedNodes: { { node: Snapshot, instance: roblox.Instance, where: string } } = {}

	-- Pre-collect all instances needing XML deserialization (exact Vector3/CFrame floats or unsupported enums)
	-- and deserialize them in a single XML document batch instead of one deserializeModel call per instance.
	local batchNodes: { Snapshot } = {}
	local batchXml: { string } = {}
	local batchSkipProps: { [Snapshot]: { [string]: boolean } } = {}
	local function collectXmlBatch(node: Snapshot, parentClass: string?)
		if
			not (parentClass == "DataModel" and values.isService(node.className))
			and not (node.instance and (node.instance :: roblox.Instance).ClassName == node.className)
			and next(node.properties) ~= nil
		then
			local xmlParts: { string }? = nil
			local skipProps: { [string]: boolean }? = nil
			for propName, value in node.properties do
				local kind = typeof(value)
				if kind == "Vector3" or kind == "CFrame" or kind == "EnumItem" then
					local xml = xmlProp(node.className, propName, value)
					if xml then
						if not xmlParts then
							xmlParts = {}
							skipProps = {}
						end
						table.insert(xmlParts :: { string }, xml)
						local sp = skipProps :: { [string]: boolean }
						sp[propName] = true
					end
				end
			end
			if xmlParts then
				local idx = #batchNodes + 1
				batchNodes[idx] = node
				batchXml[idx] =
					`<Item class="{node.className}" referent="{idx}"><Properties><string name="Name">x</string>{table.concat(
						xmlParts
					)}</Properties></Item>`
				batchSkipProps[node] = skipProps :: { [string]: boolean }
			end
		end
		for _, child in node.children do
			collectXmlBatch(child, node.className)
		end
	end
	collectXmlBatch(root, nil)

	local preBuilt: { [Snapshot]: roblox.Instance } = {}
	if #batchXml > 0 then
		local doc = `<roblox version="4">{table.concat(batchXml)}</roblox>`
		local ok, decoded = pcall(roblox.deserializeModel, doc)
		if ok and #decoded == #batchNodes then
			for i = 1, #batchNodes do
				preBuilt[batchNodes[i]] = decoded[i]
			end
		end
	end

	local function instantiate(
		node: Snapshot,
		parent: roblox.Instance?,
		where: string
	): (roblox.Instance, boolean)
		local instance: roblox.Instance
		local skipProps: { [string]: boolean }? = nil
		local childrenPreattached = false
		if parent and parent.ClassName == "DataModel" and values.isService(node.className) then
			instance = (parent :: any):GetService(node.className)
		elseif node.instance and (node.instance :: roblox.Instance).ClassName == node.className then
			local orig = node.instance :: roblox.Instance
			local existingClone = origToCloned[orig]
			if not existingClone then
				local targetRoot = if consumeInstances then orig else orig:Clone()
				mapClonedSubtree(orig, targetRoot, origToCloned, refMap)
				existingClone = targetRoot
			end
			instance = existingClone
			if childrenMatchOrig(node, orig) then
				childrenPreattached = true
			else
				for _, child in instance:GetChildren() do
					if origToCloned[child] then
						child.Parent = nil
					else
						child:Destroy()
					end
				end
				table.insert(clonedNodes, { orig = orig, clone = instance, node = node })
			end
		elseif preBuilt[node] then
			instance = preBuilt[node]
			skipProps = batchSkipProps[node]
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
					fail(`{where}: cannot create an instance of class {node.className}: {errorText(decoded)}`)
				end
				instance = decoded[1]
			else
				local ok, result = pcall(roblox.Instance.new, node.className)
				if not ok then
					ok, result = pcall(newUnknownClass, node.className)
				end
				if not ok then
					fail(`{where}: cannot create an instance of class {node.className}: {errorText(result)}`)
				end
				instance = result
			end
		end
		nodeToInstance[node] = instance
		table.insert(orderedNodes, { node = node, instance = instance, where = where })
		if instance.Name ~= node.name then
			instance.Name = node.name
		end
		apply(instance, node, where, skipProps)
		for _, child in node.children do
			local childInstance, childPreattached = instantiate(child, instance, `{where}.{child.name}`)
			if not childrenPreattached or not childPreattached then
				childInstance.Parent = instance
			end
		end
		return instance, childrenPreattached
	end

	local result = instantiate(root, nil, root.name)
	-- Remap internal Refs only for cloned nodes whose subtree structure was modified.
	for _, entry in clonedNodes do
		for _, propName in snapshotLib.refPropertiesOf(entry.orig.ClassName) do
			if entry.node.properties[propName] ~= nil then
				continue
			end
			local ok, value = pcall(getProp, entry.orig, propName)
			local kind = if ok then typeof(value) else ""
			if kind == "Instance" then
				local mapped = refMap[value]
				pcall(setProp, entry.clone, propName, mapped)
			end
		end
	end
	-- Resolve Rojo_Target_<Prop> attributes once every instance in the tree exists (patch_apply.rs).
	local lookup = snapshotLib.refLookup(root)
	for _, entry in orderedNodes do
		local refs = snapshotLib.targetRefs(entry.node, lookup)
		if next(refs) ~= nil then
			local propNames: { string } = {}
			for propName in refs do
				table.insert(propNames, propName)
			end
			table.sort(propNames)
			for _, propName in propNames do
				local targetInstance = nodeToInstance[refs[propName]]
				if targetInstance then
					local ok, err = pcall(setProp, entry.instance, propName, targetInstance)
					if not ok then
						fail(`{entry.where}: cannot set {entry.node.className}.{propName}: {err}`)
					end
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
	local instance = dom.instantiate(root, { consumeInstances = true })
	if isPlace then
		return roblox.serializePlace(instance :: any, xml)
	end
	return roblox.serializeModel({ instance }, xml)
end

return dom
