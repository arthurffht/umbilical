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
	"Axes",
	"BinaryString",
	"Bool",
	"BrickColor",
	"CFrame",
	"Color3",
	"Color3uint8",
	"ColorSequence",
	"Content",
	"ContentId",
	"Enum",
	"EnumItem",
	"Faces",
	"Float32",
	"Float64",
	"Font",
	"Int32",
	"Int64",
	"NumberRange",
	"NumberSequence",
	"OptionalCFrame",
	"PhysicalProperties",
	"Ray",
	"Rect",
	"SharedString",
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
	"MaterialColors",
	"NetAssetRef",
	"Ref",
	"Region3",
	"Region3int16",
	"SecurityCapabilities",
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

local datatypeCache: { [string]: { [string]: string | false } } = {}
local scriptableCache: { [string]: { [string]: boolean } } = {}
local serviceCache: { [string]: boolean } = {}
local enumCache: { [string]: any } = {}

-- The property's datatype ("Vector3", "Enum.Material", ...), searching superclasses like Rojo.
function values.datatype(className: string, propName: string): string?
	local classMap = datatypeCache[className]
	if classMap then
		local cached = classMap[propName]
		if cached ~= nil then
			return if type(cached) == "string" then cached else nil
		end
	else
		classMap = {}
		datatypeCache[className] = classMap
	end
	local found: string? = nil
	local current: string? = className
	while current do
		local class = db:GetClass(current)
		if not class then
			break
		end
		local prop = class.Properties[propName]
		if prop then
			found = prop.Datatype
			break
		end
		current = class.Superclass
	end
	classMap[propName] = if found ~= nil then found else false
	return found
end

-- Whether a Studio plugin can set the property. NotScriptable ones (Workspace.UseFixedSimulation, ...) only come
-- from the place file that `build` writes. Attributes and tags have their own API.
function values.isScriptable(className: string, propName: string): boolean
	if propName == values.ATTRIBUTES or propName == values.TAGS then
		return true
	end
	local classMap = scriptableCache[className]
	if classMap then
		local cached = classMap[propName]
		if cached ~= nil then
			return cached
		end
	else
		classMap = {}
		scriptableCache[className] = classMap
	end
	local result = true
	local current: string? = className
	while current do
		local class = db:GetClass(current)
		if not class then
			break
		end
		local prop = class.Properties[propName]
		if prop then
			result = table.find(prop.Tags, "NotScriptable") == nil
			break
		end
		current = class.Superclass
	end
	classMap[propName] = result
	return result
end

function values.isService(className: string): boolean
	local cached = serviceCache[className]
	if cached ~= nil then
		return cached
	end
	local class = db:GetClass(className)
	local result = class ~= nil and table.find(class.Tags, "Service") ~= nil
	serviceCache[className] = result
	return result
end

local function enumItem(enumName: string, item: string | number): any
	local enum = enumCache[enumName]
	if enum == nil then
		enum = db:GetEnum(enumName) or false
		enumCache[enumName] = enum
	end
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

local AXIS_ENUMS: { [string]: any } = {
	X = R.Enum.Axis.X,
	Y = R.Enum.Axis.Y,
	Z = R.Enum.Axis.Z,
}

local FACE_ENUMS: { [string]: any } = {
	Right = R.Enum.NormalId.Right,
	Top = R.Enum.NormalId.Top,
	Back = R.Enum.NormalId.Back,
	Left = R.Enum.NormalId.Left,
	Bottom = R.Enum.NormalId.Bottom,
	Front = R.Enum.NormalId.Front,
}

local BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local BASE64_LOOKUP: { [number]: number } = {}
for i = 1, #BASE64_ALPHABET do
	BASE64_LOOKUP[string.byte(BASE64_ALPHABET, i)] = i - 1
end

local function decodeBase64(encoded: string): string
	local len = #encoded
	if len == 0 then
		return ""
	end
	if len % 4 ~= 0 then
		error("invalid base64 length", 0)
	end
	local padding = 0
	if string.byte(encoded, len) == 61 then
		padding += 1
		if string.byte(encoded, len - 1) == 61 then
			padding += 1
		end
	end
	local out: { string } = {}
	local limit = if padding > 0 then len - 4 else len
	for i = 1, limit, 4 do
		local a = BASE64_LOOKUP[string.byte(encoded, i)]
		local b = BASE64_LOOKUP[string.byte(encoded, i + 1)]
		local c = BASE64_LOOKUP[string.byte(encoded, i + 2)]
		local d = BASE64_LOOKUP[string.byte(encoded, i + 3)]
		if not a or not b or not c or not d then
			error("invalid base64 character", 0)
		end
		local n = bit32.bor(bit32.lshift(a, 18), bit32.lshift(b, 12), bit32.lshift(c, 6), d)
		table.insert(
			out,
			string.char(bit32.rshift(n, 16), bit32.band(bit32.rshift(n, 8), 255), bit32.band(n, 255))
		)
	end
	if padding > 0 then
		local i = len - 3
		local a = BASE64_LOOKUP[string.byte(encoded, i)]
		local b = BASE64_LOOKUP[string.byte(encoded, i + 1)]
		if not a or not b then
			error("invalid base64 character", 0)
		end
		if padding == 2 then
			local n = bit32.bor(bit32.lshift(a, 6), b)
			table.insert(out, string.char(bit32.rshift(n, 4)))
		else
			local c = BASE64_LOOKUP[string.byte(encoded, i + 2)]
			if not c then
				error("invalid base64 character", 0)
			end
			local n = bit32.bor(bit32.lshift(a, 12), bit32.lshift(b, 6), c)
			table.insert(out, string.char(bit32.rshift(n, 10), bit32.band(bit32.rshift(n, 2), 255)))
		end
	end
	return table.concat(out)
end

local function cframe(raw: any): any
	if type(raw) ~= "table" or isArray(raw) then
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
		if raw == "None" then
			return R.Content.none
		elseif type(raw) == "table" and not isArray(raw) then
			local key = next(raw)
			if key == "Uri" and next(raw, key) == nil and type(raw.Uri) == "string" then
				return if raw.Uri == "" then R.Content.none else R.Content.fromUri(raw.Uri)
			elseif key == "Object" and next(raw, key) == nil then
				error("Content Object (Ref) values are not supported by Umbilical yet", 0)
			end
		end
		error('expected "None" or { Uri: "<string>" }', 0)
	elseif typeName == "BinaryString" or typeName == "SharedString" then
		if type(raw) ~= "string" then
			error("expected a base64 string", 0)
		end
		return decodeBase64(raw)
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
	elseif typeName == "CFrame" or typeName == "OptionalCFrame" then
		return cframe(raw)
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
	elseif typeName == "EnumItem" then
		if
			type(raw) ~= "table"
			or isArray(raw)
			or type(raw.type) ~= "string"
			or type(raw.value) ~= "number"
			or raw.value < 0
			or raw.value >= 2 ^ 32
			or raw.value ~= math.floor(raw.value)
		then
			error("expected { type: <enumName>, value: <u32> }", 0)
		end
		return enumItem(raw.type, raw.value)
	elseif typeName == "Axes" then
		if not isArray(raw) then
			error('expected an array of "X", "Y", "Z"', 0)
		end
		local out = {}
		for _, axis in raw do
			local item = if type(axis) == "string" then AXIS_ENUMS[axis] else nil
			if not item then
				error(`invalid axis {tostring(axis)}: expected "X", "Y", or "Z"`, 0)
			end
			table.insert(out, item)
		end
		return R.Axes.new(table.unpack(out))
	elseif typeName == "Faces" then
		if not isArray(raw) then
			error('expected an array of "Right", "Top", "Back", "Left", "Bottom", "Front"', 0)
		end
		local out = {}
		for _, face in raw do
			local item = if type(face) == "string" then FACE_ENUMS[face] else nil
			if not item then
				error(
					`invalid face {tostring(face)}: expected "Right", "Top", "Back", "Left", "Bottom", or "Front"`,
					0
				)
			end
			table.insert(out, item)
		end
		return R.Faces.new(table.unpack(out))
	elseif typeName == "Ray" then
		if type(raw) ~= "table" or isArray(raw) then
			error("expected { origin: [x, y, z], direction: [x, y, z] }", 0)
		end
		local origin = numbers(raw.origin, 3, "origin: [x, y, z]")
		local direction = numbers(raw.direction, 3, "direction: [x, y, z]")
		return R.Ray.new(
			R.Vector3.new(origin[1], origin[2], origin[3]),
			R.Vector3.new(direction[1], direction[2], direction[3])
		)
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
	elseif datatype == "String" or datatype == "ContentId" then
		if type(raw) ~= "string" then
			wrong()
		end
		return fromVariant(datatype, raw)
	elseif datatype == "Content" then
		if type(raw) ~= "string" then
			wrong()
		end
		return if raw == "" then R.Content.none else R.Content.fromUri(raw)
	elseif datatype == "Tags" then
		return if isArray(raw) then fromVariant("Tags", raw) else wrong()
	elseif datatype == "Vector2" and isArray(raw) and #raw == 2 then
		return fromVariant("Vector2", raw)
	elseif
		(datatype == "Vector3" or datatype == "Color3" or datatype == "Color3uint8")
		and isArray(raw)
		and #raw == 3
	then
		return fromVariant(datatype, raw)
	elseif datatype == "CFrame" and isArray(raw) and #raw == 12 then
		local v = numbers(raw, 12, "12 numbers")
		return R.CFrame.new(v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10], v[11], v[12])
	elseif datatype == "Attributes" and type(raw) == "table" then
		return attributes(raw)
	elseif datatype == "Font" and type(raw) == "table" and not isArray(raw) then
		return font(raw)
	elseif datatype == "Ref" and type(raw) == "string" then
		error(
			`cannot resolve Ref property {className}.{propName} as a string; use an attribute named Rojo_Target_{propName}`,
			0
		)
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
