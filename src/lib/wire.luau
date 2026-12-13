--!strict
-- Property values on the wire (docs/reference/protocol.md): a JSON object with one key naming the type, e.g.
-- { "Vector3": [1, 2, 3] }. `encode` turns a resolved value (Lune datatypes, see values.luau) into that form;
-- `decode` turns it back into Lune values, as the Studio plugin does with Roblox's own datatypes.

local roblox = require("@lune/roblox")

local R = roblox :: any

local wire = {}

export type RefValue = { Ref: string }

function wire.ref(id: string): RefValue
	return { Ref = id }
end

local function isRefValue(value: any): boolean
	return type(value) == "table"
		and type(value.Ref) == "string"
		and next(value) == "Ref"
		and next(value, "Ref") == nil
end

local ENCODABLE_KINDS: { [string]: boolean } = {
	string = true,
	boolean = true,
	EnumItem = true,
	Vector2 = true,
	Vector2int16 = true,
	Vector3 = true,
	Vector3int16 = true,
	Color3 = true,
	CFrame = true,
	UDim = true,
	UDim2 = true,
	NumberRange = true,
	Rect = true,
	BrickColor = true,
	NumberSequence = true,
	ColorSequence = true,
	Font = true,
	PhysicalProperties = true,
	Content = true,
}

function wire.canEncode(value: any, name: string?): boolean
	if name == "Attributes" then
		if type(value) ~= "table" then
			return false
		end
		for _, attributeValue in value do
			if not wire.canEncode(attributeValue) then
				return false
			end
		end
		return true
	elseif name == "Tags" then
		if type(value) ~= "table" then
			return false
		end
		for _, tag in value do
			if type(tag) ~= "string" then
				return false
			end
		end
		return true
	end
	local kind = typeof(value)
	if kind == "number" then
		return true
	elseif name ~= "Attributes" and name ~= "Tags" and isRefValue(value) then
		return true
	end
	return ENCODABLE_KINDS[kind] == true
end

local function encodeNumber(n: number): number | string
	if n ~= n then
		return "nan"
	elseif n == math.huge then
		return "inf"
	elseif n == -math.huge then
		return "-inf"
	end
	return n
end

local function decodeNumber(v: any): number
	if type(v) == "number" then
		return v
	elseif v == "inf" then
		return math.huge
	elseif v == "-inf" then
		return -math.huge
	elseif v == "nan" then
		return 0 / 0
	end
	error(`invalid wire number {tostring(v)}`, 0)
end

local function enumParts(item: any): (string, string)
	local enumName, itemName = string.match(tostring(item), "Enum%.([%w_]+)%.([%w_]+)")
	return enumName :: string, itemName :: string
end

-- `name` is the property name: "Attributes" and "Tags" hold a map and an array.
function wire.encode(value: any, name: string?): { [string]: any }
	if name == "Attributes" then
		local out: { [string]: any } = {}
		for attribute, attributeValue in value do
			out[attribute] = wire.encode(attributeValue)
		end
		return { Attributes = out }
	elseif name == "Tags" then
		return { Tags = table.clone(value) }
	elseif isRefValue(value) then
		return { Ref = value.Ref }
	end
	local kind = typeof(value)
	if kind == "string" then
		return { String = value }
	elseif kind == "boolean" then
		return { Bool = value }
	elseif kind == "number" then
		return { Number = encodeNumber(value) }
	elseif kind == "EnumItem" then
		local enumName, itemName = enumParts(value)
		return { Enum = { enumName, itemName } }
	elseif kind == "Vector2" then
		return { Vector2 = { encodeNumber(value.X), encodeNumber(value.Y) } }
	elseif kind == "Vector2int16" then
		return { Vector2int16 = { value.X, value.Y } }
	elseif kind == "Vector3" then
		return { Vector3 = { encodeNumber(value.X), encodeNumber(value.Y), encodeNumber(value.Z) } }
	elseif kind == "Vector3int16" then
		return { Vector3int16 = { value.X, value.Y, value.Z } }
	elseif kind == "Color3" then
		return { Color3 = { encodeNumber(value.R), encodeNumber(value.G), encodeNumber(value.B) } }
	elseif kind == "CFrame" then
		local c = { value:GetComponents() }
		local encoded = table.create(#c)
		for i, comp in c do
			encoded[i] = encodeNumber(comp)
		end
		return { CFrame = encoded }
	elseif kind == "UDim" then
		return { UDim = { encodeNumber(value.Scale), encodeNumber(value.Offset) } }
	elseif kind == "UDim2" then
		return {
			UDim2 = {
				encodeNumber(value.X.Scale),
				encodeNumber(value.X.Offset),
				encodeNumber(value.Y.Scale),
				encodeNumber(value.Y.Offset),
			},
		}
	elseif kind == "NumberRange" then
		return { NumberRange = { encodeNumber(value.Min), encodeNumber(value.Max) } }
	elseif kind == "Rect" then
		return {
			Rect = {
				encodeNumber(value.Min.X),
				encodeNumber(value.Min.Y),
				encodeNumber(value.Max.X),
				encodeNumber(value.Max.Y),
			},
		}
	elseif kind == "BrickColor" then
		return { BrickColor = value.Number }
	elseif kind == "NumberSequence" then
		local out = {}
		for _, k in value.Keypoints do
			table.insert(out, { encodeNumber(k.Time), encodeNumber(k.Value), encodeNumber(k.Envelope) })
		end
		return { NumberSequence = out }
	elseif kind == "ColorSequence" then
		local out = {}
		for _, k in value.Keypoints do
			table.insert(out, {
				encodeNumber(k.Time),
				encodeNumber(k.Value.R),
				encodeNumber(k.Value.G),
				encodeNumber(k.Value.B),
			})
		end
		return { ColorSequence = out }
	elseif kind == "Font" then
		local _, weight = enumParts(value.Weight)
		local _, style = enumParts(value.Style)
		return { Font = { value.Family, weight, style } }
	elseif kind == "PhysicalProperties" then
		return {
			PhysicalProperties = {
				encodeNumber(value.Density),
				encodeNumber(value.Friction),
				encodeNumber(value.Elasticity),
				encodeNumber(value.FrictionWeight),
				encodeNumber(value.ElasticityWeight),
			},
		}
	elseif kind == "Content" then
		return { Content = value.Uri or "" }
	elseif kind == "Axes" then
		local axes = {}
		for _, axis in { "X", "Y", "Z" } do
			if value[axis] then
				table.insert(axes, axis)
			end
		end
		return { Axes = axes }
	elseif kind == "Faces" then
		local faces = {}
		for _, face in { "Right", "Top", "Back", "Left", "Bottom", "Front" } do
			if value[face] then
				table.insert(faces, face)
			end
		end
		return { Faces = faces }
	elseif kind == "Ray" then
		return {
			Ray = {
				encodeNumber(value.Origin.X),
				encodeNumber(value.Origin.Y),
				encodeNumber(value.Origin.Z),
				encodeNumber(value.Direction.X),
				encodeNumber(value.Direction.Y),
				encodeNumber(value.Direction.Z),
			},
		}
	end
	error(`{kind} values cannot be sent to Studio yet`, 0)
end

function wire.decode(encoded: { [string]: any }): any
	local kind, v = next(encoded)
	if kind == nil then
		return nil
	elseif kind == "String" or kind == "Bool" then
		return v
	elseif kind == "Number" then
		return decodeNumber(v)
	elseif kind == "Ref" then
		return if type(v) == "string" then { Ref = v } else nil
	elseif kind == "Enum" then
		return R.Enum[v[1]][v[2]]
	elseif kind == "Vector2" then
		return R.Vector2.new(decodeNumber(v[1]), decodeNumber(v[2]))
	elseif kind == "Vector2int16" then
		return R.Vector2int16.new(v[1], v[2])
	elseif kind == "Vector3" then
		return R.Vector3.new(decodeNumber(v[1]), decodeNumber(v[2]), decodeNumber(v[3]))
	elseif kind == "Vector3int16" then
		return R.Vector3int16.new(v[1], v[2], v[3])
	elseif kind == "Color3" then
		return R.Color3.new(decodeNumber(v[1]), decodeNumber(v[2]), decodeNumber(v[3]))
	elseif kind == "CFrame" then
		return R.CFrame.new(
			decodeNumber(v[1]),
			decodeNumber(v[2]),
			decodeNumber(v[3]),
			decodeNumber(v[4]),
			decodeNumber(v[5]),
			decodeNumber(v[6]),
			decodeNumber(v[7]),
			decodeNumber(v[8]),
			decodeNumber(v[9]),
			decodeNumber(v[10]),
			decodeNumber(v[11]),
			decodeNumber(v[12])
		)
	elseif kind == "UDim" then
		return R.UDim.new(decodeNumber(v[1]), decodeNumber(v[2]))
	elseif kind == "UDim2" then
		return R.UDim2.new(decodeNumber(v[1]), decodeNumber(v[2]), decodeNumber(v[3]), decodeNumber(v[4]))
	elseif kind == "NumberRange" then
		return R.NumberRange.new(decodeNumber(v[1]), decodeNumber(v[2]))
	elseif kind == "Rect" then
		return R.Rect.new(decodeNumber(v[1]), decodeNumber(v[2]), decodeNumber(v[3]), decodeNumber(v[4]))
	elseif kind == "BrickColor" then
		return R.BrickColor.new(v)
	elseif kind == "NumberSequence" then
		local keypoints = {}
		for _, k in v do
			table.insert(
				keypoints,
				R.NumberSequenceKeypoint.new(decodeNumber(k[1]), decodeNumber(k[2]), decodeNumber(k[3]))
			)
		end
		return R.NumberSequence.new(keypoints)
	elseif kind == "ColorSequence" then
		local keypoints = {}
		for _, k in v do
			table.insert(
				keypoints,
				R.ColorSequenceKeypoint.new(
					decodeNumber(k[1]),
					R.Color3.new(decodeNumber(k[2]), decodeNumber(k[3]), decodeNumber(k[4]))
				)
			)
		end
		return R.ColorSequence.new(keypoints)
	elseif kind == "Font" then
		return R.Font.new(v[1], R.Enum.FontWeight[v[2]], R.Enum.FontStyle[v[3]])
	elseif kind == "PhysicalProperties" then
		return R.PhysicalProperties.new(
			decodeNumber(v[1]),
			decodeNumber(v[2]),
			decodeNumber(v[3]),
			decodeNumber(v[4]),
			decodeNumber(v[5])
		)
	elseif kind == "Content" then
		return if v == "" then R.Content.none else R.Content.fromUri(v)
	elseif kind == "Axes" then
		local axes = {}
		for _, axis in v do
			table.insert(axes, R.Enum.Axis[axis])
		end
		return R.Axes.new(table.unpack(axes))
	elseif kind == "Faces" then
		local faces = {}
		for _, face in v do
			table.insert(faces, R.Enum.NormalId[face])
		end
		return R.Faces.new(table.unpack(faces))
	elseif kind == "Ray" then
		return R.Ray.new(
			R.Vector3.new(decodeNumber(v[1]), decodeNumber(v[2]), decodeNumber(v[3])),
			R.Vector3.new(decodeNumber(v[4]), decodeNumber(v[5]), decodeNumber(v[6]))
		)
	elseif kind == "Attributes" then
		local out: { [string]: any } = {}
		for attribute, attributeValue in v do
			out[attribute] = wire.decode(attributeValue)
		end
		return out
	elseif kind == "Tags" then
		return table.clone(v)
	end
	error(`unknown wire value type {tostring(kind)}`, 0)
end

local FLOAT_DATATYPES: { [string]: boolean } = {
	Vector2 = true,
	Vector3 = true,
	Color3 = true,
	CFrame = true,
	UDim = true,
	UDim2 = true,
	NumberRange = true,
	Rect = true,
	NumberSequence = true,
	ColorSequence = true,
	PhysicalProperties = true,
	Ray = true,
}

-- Whether two resolved values are the same: by value for datatypes, deeply for attribute maps and tag lists.
function wire.equal(a: any, b: any): boolean
	if a == b then
		return true
	elseif type(a) == "table" and type(b) == "table" then
		for key, value in a do
			if not wire.equal(value, b[key]) then
				return false
			end
		end
		for key in b do
			if a[key] == nil then
				return false
			end
		end
		return true
	elseif typeof(a) ~= typeof(b) then
		return false
	elseif type(a) == "number" then
		return a ~= a and b ~= b
	elseif FLOAT_DATATYPES[typeof(a)] then
		-- Datatypes containing NaN compare unequal via `==`; compare their encoded forms (where NaN is "nan").
		return wire.equal(wire.encode(a), wire.encode(b))
	end
	return false
end

return wire
