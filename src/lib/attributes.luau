--!strict
-- Attributes in Roblox's binary format (the AttributesSerialize property), written the way rbx_types writes
-- them for Rojo: entries sorted by name, ambiguous numbers as Float64, explicit Float32 and Int32 preserved.
--
-- Lune's `Instance:SetAttribute` is not used for builds: it stores whole numbers as Int32, so 2^40 reads back
-- as 0, and the bytes differ from Rojo's.

local attributes = {}

local function str(value: string): string
	return string.pack("<I4", #value) .. value
end

local function f32(...: number): string
	local out = {}
	for _, n in { ... } do
		table.insert(out, string.pack("<f", n))
	end
	return table.concat(out)
end

local function udim(value: any): string
	return string.pack("<fi4", value.Scale, value.Offset)
end

-- rbx_types Vector3::to_normal_id: +X 0, +Y 1, +Z 2, -X 3, -Y 4, -Z 5.
local function normalId(x: number, y: number, z: number): number?
	if x == 1 and y == 0 and z == 0 then
		return 0
	elseif x == 0 and y == 1 and z == 0 then
		return 1
	elseif x == 0 and y == 0 and z == 1 then
		return 2
	elseif x == -1 and y == 0 and z == 0 then
		return 3
	elseif x == 0 and y == -1 and z == 0 then
		return 4
	elseif x == 0 and y == 0 and z == -1 then
		return 5
	end
	return nil
end

-- rbx_types Matrix3::to_basic_rotation_id: an axis-aligned rotation is one byte, from its right and up vectors
-- (the first two columns of the row-major `m`), otherwise 0 and the nine floats. Checked against Rojo.
local function rotation(m: { number }): string
	local rightId = normalId(m[1], m[4], m[7])
	local upId = normalId(m[2], m[5], m[8])
	if rightId and upId and normalId(m[3], m[6], m[9]) then
		-- The back vector must be right x up for a proper rotation.
		local bx = m[4] * m[8] - m[7] * m[5]
		local by = m[7] * m[2] - m[1] * m[8]
		local bz = m[1] * m[5] - m[4] * m[2]
		if bx == m[3] and by == m[6] and bz == m[9] then
			return string.char(6 * rightId + upId + 1)
		end
	end
	return "\0" .. f32(table.unpack(m))
end

local function encodeValue(name: string, value: any, explicitType: string?): string
	local kind = typeof(value)
	if kind == "string" then
		return "\2" .. str(value)
	elseif kind == "boolean" then
		return "\3" .. string.char(if value then 1 else 0)
	elseif kind == "number" then
		if explicitType == "Int32" then
			return "\4" .. string.pack("<i4", value)
		elseif explicitType == "Float32" then
			return "\5" .. string.pack("<f", value)
		end
		return "\6" .. string.pack("<d", value)
	elseif kind == "UDim" then
		return "\9" .. udim(value)
	elseif kind == "UDim2" then
		return "\10" .. udim(value.X) .. udim(value.Y)
	elseif kind == "BrickColor" then
		return "\14" .. string.pack("<I4", value.Number)
	elseif kind == "Color3" then
		return "\15" .. f32(value.R, value.G, value.B)
	elseif kind == "Vector2" then
		return "\16" .. f32(value.X, value.Y)
	elseif kind == "Vector3" then
		return "\17" .. f32(value.X, value.Y, value.Z)
	elseif kind == "CFrame" then
		local c = { value:GetComponents() }
		return "\20" .. f32(c[1], c[2], c[3]) .. rotation({ table.unpack(c, 4, 12) })
	elseif kind == "EnumItem" then
		local enumName = string.match(tostring(value), "^Enum%.([%w_]+)%.")
		if enumName then
			return "\21" .. str(enumName) .. string.pack("<I4", value.Value)
		end
	elseif kind == "NumberSequence" then
		local out = { "\23", string.pack("<I4", #value.Keypoints) }
		for _, k in value.Keypoints do
			table.insert(out, f32(k.Envelope, k.Time, k.Value))
		end
		return table.concat(out)
	elseif kind == "ColorSequence" then
		local out = { "\25", string.pack("<I4", #value.Keypoints) }
		for _, k in value.Keypoints do
			table.insert(out, f32(0, k.Time, k.Value.R, k.Value.G, k.Value.B))
		end
		return table.concat(out)
	elseif kind == "NumberRange" then
		return "\27" .. f32(value.Min, value.Max)
	elseif kind == "Rect" then
		return "\28" .. f32(value.Min.X, value.Min.Y, value.Max.X, value.Max.Y)
	elseif kind == "Font" then
		return "\33"
			.. string.pack("<I2B", value.Weight.Value, value.Style.Value)
			.. str(value.Family)
			.. str("")
	end
	error(`attribute {name}: {kind} values are not supported by Umbilical yet`, 0)
end

function attributes.encode(map: { [string]: any }, types: { [string]: string }?): string
	local names: { string } = {}
	for name in map do
		table.insert(names, name)
	end
	if #names == 0 then
		return ""
	end
	table.sort(names)
	local explicitTypes = types
	if explicitTypes == nil then
		local meta = getmetatable(map :: any)
		if type(meta) == "table" then
			explicitTypes = meta.__attributeTypes
		end
	end
	local out = { string.pack("<I4", #names) }
	for _, name in names do
		table.insert(out, str(name))
		table.insert(out, encodeValue(name, map[name], if explicitTypes then explicitTypes[name] else nil))
	end
	return table.concat(out)
end

return attributes
