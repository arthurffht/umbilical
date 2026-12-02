--!strict
-- Property and attribute values from project and meta files, resolved the way Rojo 7.7 does it
-- (src/resolution.rs): a fully qualified value names its type (`{ "Vector3": [1, 2, 3] }`), an ambiguous one
-- (`[1, 2, 3]`, `"Asphalt"`, `true`) takes its type from the property in the reflection database.

local roblox = require("@lune/roblox")

local R = roblox :: any
local db = roblox.getReflectionDatabase()

local values = {}

-- Attribute and tag maps travel with the other properties under these names, as in Rojo.
values.ATTRIBUTES = "Attributes"
values.TAGS = "Tags"

local SUPPORTED_TYPES = {
	"Attributes",
	"Bool",
	"BrickColor",
	"CFrame",
	"Color3",
	"Color3uint8",
	"ColorSequence",
	"Content",
	"ContentId",
	"Enum",
	"Float32",
	"Float64",
	"Font",
	"Int32",
	"Int64",
	"NumberRange",
	"NumberSequence",
	"PhysicalProperties",
	"Rect",
	"String",
	"Tags",
	"UDim",
	"UDim2",
	"Vector2",
	"Vector2int16",
	"Vector3",
	"Vector3int16",
}
-- Rojo accepts these too; Umbilical reports them instead of guessing.
local UNSUPPORTED_TYPES = {
	"Axes",
	"BinaryString",
	"EnumItem",
	"Faces",
	"MaterialColors",
	"NetAssetRef",
	"OptionalCFrame",
	"Ray",
	"Ref",
	"Region3",
	"Region3int16",
	"SecurityCapabilities",
	"SharedString",
	"UniqueId",
}

local variantTypes: { [string]: boolean } = {}
for _, name in SUPPORTED_TYPES do
	variantTypes[name] = true
end
for _, name in UNSUPPORTED_TYPES do
	variantTypes[name] = false
end

local function isArray(value: any): boolean
	if type(value) ~= "table" then
		return false
	end
	local count = 0
	for _ in value do
		count += 1
	end
	return count == #value
end

local function numbers(value: any, count: number, what: string): { number }
	if not isArray(value) or #value ~= count then
		error(`expected {what}`, 0)
	end
	for _, n in value do
		if type(n) ~= "number" then
			error(`expected {what}`, 0)
		end
	end
	return value
end

-- The property's datatype ("Vector3", "Enum.Material", ...), searching superclasses like Rojo.
function values.datatype(className: string, propName: string): string?
	local current: string? = className
	while current do
		local class = db:GetClass(current)
		if not class then
			return nil
		end
		local prop = class.Properties[propName]
		if prop then
			return prop.Datatype
		end
		current = class.Superclass
	end
	return nil
end

-- Whether a Studio plugin can set the property. NotScriptable ones (Workspace.UseFixedSimulation, ...) only come
-- from the place file that `build` writes. Attributes and tags have their own API.
function values.isScriptable(className: string, propName: string): boolean
	if propName == values.ATTRIBUTES or propName == values.TAGS then
		return true
	end
	local current: string? = className
	while current do
		local class = db:GetClass(current)
		if not class then
			return true
		end
		local prop = class.Properties[propName]
		if prop then
			return table.find(prop.Tags, "NotScriptable") == nil
		end
		current = class.Superclass
	end
	return true
end

function values.isService(className: string): boolean
	local class = db:GetClass(className)
	return class ~= nil and table.find(class.Tags, "Service") ~= nil
end

local function enumItem(enumName: string, item: string | number): any
	local enum = db:GetEnum(enumName)
	if not enum then
		error(`unknown enum {enumName}`, 0)
	end
	if type(item) == "number" then
		for name, value in enum.Items do
			if value == item then
				return R.Enum[enumName][name]
			end
		end
		error(`{item} is not a value of the {enumName} enum`, 0)
	end
	if enum.Items[item] == nil then
		local names: { string } = {}
		for name in enum.Items do
			table.insert(names, name)
		end
		table.sort(names)
		local examples = table.concat(names, ", ", 1, math.min(#names, 9))
		error(`got {item} but expected a member of the {enumName} enum such as {examples}`, 0)
	end
	return R.Enum[enumName][item]
end

local function truncate(n: number): number
	return if n < 0 then math.ceil(n) else math.floor(n)
end

local function font(raw: any): any
	if type(raw) ~= "table" or type(raw.family) ~= "string" then
		error("expected a Font object with family, weight and style", 0)
	end
	local weight = enumItem("FontWeight", if type(raw.weight) == "string" then raw.weight else "Regular")
	local style = enumItem("FontStyle", if type(raw.style) == "string" then raw.style else "Normal")
	return R.Font.new(raw.family, weight, style)
end

local fullyQualified: (raw: any) -> string?
local resolveUnambiguous: (raw: any) -> any

local function attributes(raw: any): { [string]: any }
	if type(raw) ~= "table" or (next(raw) ~= nil and isArray(raw)) then
		error("expected an object of attributes", 0)
	end
	local out: { [string]: any } = {}
	local kinds: { [string]: string }? = nil
	for name, value in raw do
		if string.sub(name, 1, 12) == "Rojo_Target_" or string.sub(name, 1, 7) == "Rojo_Id" then
			error(`attribute {name}: Rojo references are not supported by Umbilical yet`, 0)
		end
		local ok, result = pcall(resolveUnambiguous, value)
		if not ok then
			error(`attribute {name}: {result}`, 0)
		end
		out[name] = result
		local typeName = fullyQualified(value)
		if typeName == "Float32" or typeName == "Int32" then
			if not kinds then
				kinds = {}
			end
			(kinds :: { [string]: string })[name] = typeName
		end
	end
	if kinds then
		setmetatable(out :: any, { __attributeTypes = kinds })
	end
	return out
end

-- A fully qualified value: `{ "<Type>": <value> }`. `enumName` comes from the property, for `{ "Enum": 5 }`.
local function fromVariant(typeName: string, raw: any, enumName: string?): any
	if typeName == "Bool" then
		if type(raw) ~= "boolean" then
			error("expected a boolean", 0)
		end
		return raw
	elseif typeName == "String" or typeName == "ContentId" then
		if type(raw) ~= "string" then
			error("expected a string", 0)
		end
		return raw
	elseif typeName == "Content" then
		if type(raw) ~= "string" then
			error("expected a string (Content objects are not supported by Umbilical yet)", 0)
		end
		return if raw == "" then R.Content.none else R.Content.fromUri(raw)
	elseif typeName == "Float32" or typeName == "Float64" then
		if type(raw) ~= "number" then
			error("expected a number", 0)
		end
		return raw
	elseif typeName == "Int32" or typeName == "Int64" then
		if type(raw) ~= "number" then
			error("expected a number", 0)
		end
		return truncate(raw)
	elseif typeName == "Vector2" then
		local v = numbers(raw, 2, "[x, y]")
		return R.Vector2.new(v[1], v[2])
	elseif typeName == "Vector2int16" then
		local v = numbers(raw, 2, "[x, y]")
		return R.Vector2int16.new(v[1], v[2])
	elseif typeName == "Vector3" then
		local v = numbers(raw, 3, "[x, y, z]")
		return R.Vector3.new(v[1], v[2], v[3])
	elseif typeName == "Vector3int16" then
		local v = numbers(raw, 3, "[x, y, z]")
		return R.Vector3int16.new(v[1], v[2], v[3])
	elseif typeName == "Color3" then
		local v = numbers(raw, 3, "[r, g, b]")
		return R.Color3.new(v[1], v[2], v[3])
	elseif typeName == "Color3uint8" then
		local v = numbers(raw, 3, "[r, g, b] from 0 to 255")
		return R.Color3.fromRGB(v[1], v[2], v[3])
	elseif typeName == "CFrame" then
		if type(raw) ~= "table" then
			error("expected { position: [x, y, z], orientation: [[3], [3], [3]] }", 0)
		end
		local p = numbers(raw.position, 3, "position: [x, y, z]")
		local o = raw.orientation
		if not isArray(o) or #o ~= 3 then
			error("expected orientation: three rows of three numbers", 0)
		end
		local x = numbers(o[1], 3, "orientation: three rows of three numbers")
		local y = numbers(o[2], 3, "orientation: three rows of three numbers")
		local z = numbers(o[3], 3, "orientation: three rows of three numbers")
		return R.CFrame.new(p[1], p[2], p[3], x[1], x[2], x[3], y[1], y[2], y[3], z[1], z[2], z[3])
	elseif typeName == "UDim" then
		local v = numbers(raw, 2, "[scale, offset]")
		return R.UDim.new(v[1], v[2])
	elseif typeName == "UDim2" then
		if not isArray(raw) or #raw ~= 2 then
			error("expected [[xScale, xOffset], [yScale, yOffset]]", 0)
		end
		local x = numbers(raw[1], 2, "[[xScale, xOffset], [yScale, yOffset]]")
		local y = numbers(raw[2], 2, "[[xScale, xOffset], [yScale, yOffset]]")
		return R.UDim2.new(x[1], x[2], y[1], y[2])
	elseif typeName == "NumberRange" then
		local v = numbers(raw, 2, "[min, max]")
		return R.NumberRange.new(v[1], v[2])
	elseif typeName == "Rect" then
		if not isArray(raw) or #raw ~= 2 then
			error("expected [[minX, minY], [maxX, maxY]]", 0)
		end
		local a = numbers(raw[1], 2, "[[minX, minY], [maxX, maxY]]")
		local b = numbers(raw[2], 2, "[[minX, minY], [maxX, maxY]]")
		return R.Rect.new(a[1], a[2], b[1], b[2])
	elseif typeName == "BrickColor" then
		if type(raw) ~= "number" then
			error("expected a BrickColor number", 0)
		end
		return R.BrickColor.new(raw)
	elseif typeName == "Enum" then
		if type(raw) ~= "number" then
			error("expected an enum value number", 0)
		end
		if not enumName then
			error("an Enum value needs a property with an enum type", 0)
		end
		return enumItem(enumName, raw)
	elseif typeName == "Tags" then
		if not isArray(raw) then
			error("expected an array of strings", 0)
		end
		for _, tag in raw do
			if type(tag) ~= "string" then
				error("expected an array of strings", 0)
			end
		end
		return table.clone(raw)
	elseif typeName == "Attributes" then
		return attributes(raw)
	elseif typeName == "Font" then
		return font(raw)
	elseif typeName == "NumberSequence" then
		local keypoints = if type(raw) == "table" then raw.keypoints else nil
		if not isArray(keypoints) or #keypoints < 2 then
			error("expected { keypoints: [{ time, value, envelope }, ...] }", 0)
		end
		local out = {}
		for _, k in keypoints do
			table.insert(out, R.NumberSequenceKeypoint.new(k.time, k.value, k.envelope or 0))
		end
		return R.NumberSequence.new(out)
	elseif typeName == "ColorSequence" then
		local keypoints = if type(raw) == "table" then raw.keypoints else nil
		if not isArray(keypoints) or #keypoints < 2 then
			error("expected { keypoints: [{ time, color: [r, g, b] }, ...] }", 0)
		end
		local out = {}
		for _, k in keypoints do
			local c = numbers(k.color, 3, "color: [r, g, b]")
			table.insert(out, R.ColorSequenceKeypoint.new(k.time, R.Color3.new(c[1], c[2], c[3])))
		end
		return R.ColorSequence.new(out)
	elseif typeName == "PhysicalProperties" then
		if type(raw) ~= "table" then
			error("expected { density, friction, elasticity, frictionWeight, elasticityWeight }", 0)
		end
		return R.PhysicalProperties.new(
			raw.density,
			raw.friction,
			raw.elasticity,
			raw.frictionWeight,
			raw.elasticityWeight
		)
	end
	error(`{typeName} values are not supported by Umbilical yet`, 0)
end

fullyQualified = function(raw: any): string?
	if type(raw) ~= "table" or isArray(raw) then
		return nil
	end
	local key = next(raw)
	if type(key) ~= "string" or next(raw, key) ~= nil or variantTypes[key] == nil then
		return nil
	end
	return key
end

local function describe(raw: any): string
	if type(raw) == "boolean" then
		return "a bool"
	elseif type(raw) == "string" then
		return "a string"
	elseif type(raw) == "number" then
		return "a number"
	elseif isArray(raw) then
		local allNumbers = true
		for _, v in raw do
			if type(v) ~= "number" then
				allNumbers = false
			end
		end
		if allNumbers and #raw > 0 then
			return `an array of {#raw} numbers`
		end
		return "an array of strings"
	end
	return "an object"
end

-- Resolves a value for `className.propName` from a project or meta file.
function values.resolve(className: string, propName: string, raw: any): any
	local datatype = values.datatype(className, propName)
	local typeName = fullyQualified(raw)
	if typeName then
		local enumName = if datatype and string.sub(datatype, 1, 5) == "Enum."
			then string.sub(datatype, 6)
			else nil
		return fromVariant(typeName, raw[typeName], enumName)
	end
	if not datatype then
		error(`unknown property {className}.{propName}`, 0)
	end

	local function wrong(): never
		error(
			`wrong type of value for property {className}.{propName}: expected {datatype}, got {describe(raw)}`,
			0
		)
	end

	if string.sub(datatype, 1, 5) == "Enum." then
		if type(raw) ~= "string" then
			error(
				`invalid value for property {className}.{propName}: got {describe(raw)} but expected a member of the {string.sub(
					datatype,
					6
				)} enum`,
				0
			)
		end
		local ok, result = pcall(enumItem, string.sub(datatype, 6), raw)
		if not ok then
			error(`invalid value for property {className}.{propName}: {result}`, 0)
		end
		return result
	elseif datatype == "Bool" then
		return if type(raw) == "boolean" then raw else wrong()
	elseif datatype == "Float32" or datatype == "Float64" then
		return if type(raw) == "number" then raw else wrong()
	elseif datatype == "Int32" or datatype == "Int64" then
		return if type(raw) == "number" then truncate(raw) else wrong()
	elseif datatype == "String" or datatype == "ContentId" or datatype == "Content" then
		if type(raw) ~= "string" then
			wrong()
		end
		return fromVariant(datatype, raw)
	elseif datatype == "Tags" then
		return if isArray(raw) then fromVariant("Tags", raw) else wrong()
	elseif datatype == "Vector2" and isArray(raw) and #raw == 2 then
		return fromVariant("Vector2", raw)
	elseif (datatype == "Vector3" or datatype == "Color3") and isArray(raw) and #raw == 3 then
		return fromVariant(datatype, raw)
	elseif datatype == "CFrame" and isArray(raw) and #raw == 12 then
		local v = numbers(raw, 12, "12 numbers")
		return R.CFrame.new(v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10], v[11], v[12])
	elseif datatype == "Attributes" and type(raw) == "table" then
		return attributes(raw)
	elseif datatype == "Font" and type(raw) == "table" and not isArray(raw) then
		return font(raw)
	end
	return wrong()
end

-- Resolves an attribute value: only booleans, numbers and strings can omit their type.
function values.resolveUnambiguous(raw: any): any
	local typeName = fullyQualified(raw)
	if typeName then
		return fromVariant(typeName, raw[typeName])
	end
	if type(raw) == "boolean" or type(raw) == "number" or type(raw) == "string" then
		return raw
	end
	error(`cannot resolve {describe(raw)} without a type; write it as {"{"} "<Type>": value {"}"}`, 0)
end
resolveUnambiguous = values.resolveUnambiguous

return values
