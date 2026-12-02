--!strict
-- Property values from the wire (docs/protocol.md) to Roblox values: the Studio side of src/lib/wire.luau.

local Wire = {}

function Wire.decode(encoded: { [string]: any }): any
	local kind, v = next(encoded)
	if kind == nil then
		return nil
	elseif kind == "String" or kind == "Bool" or kind == "Number" then
		return v
	elseif kind == "Ref" then
		return if type(v) == "string" then { Ref = v } else nil
	elseif kind == "Enum" then
		return (Enum :: any)[v[1]][v[2]]
	elseif kind == "Vector2" then
		return Vector2.new(v[1], v[2])
	elseif kind == "Vector2int16" then
		return Vector2int16.new(v[1], v[2])
	elseif kind == "Vector3" then
		return Vector3.new(v[1], v[2], v[3])
	elseif kind == "Vector3int16" then
		return Vector3int16.new(v[1], v[2], v[3])
	elseif kind == "Color3" then
		return Color3.new(v[1], v[2], v[3])
	elseif kind == "CFrame" then
		return CFrame.new(v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10], v[11], v[12])
	elseif kind == "UDim" then
		return UDim.new(v[1], v[2])
	elseif kind == "UDim2" then
		return UDim2.new(v[1], v[2], v[3], v[4])
	elseif kind == "NumberRange" then
		return NumberRange.new(v[1], v[2])
	elseif kind == "Rect" then
		return Rect.new(v[1], v[2], v[3], v[4])
	elseif kind == "BrickColor" then
		return BrickColor.new(v)
	elseif kind == "NumberSequence" then
		local keypoints = {}
		for _, k in v do
			table.insert(keypoints, NumberSequenceKeypoint.new(k[1], k[2], k[3]))
		end
		return NumberSequence.new(keypoints)
	elseif kind == "ColorSequence" then
		local keypoints = {}
		for _, k in v do
			table.insert(keypoints, ColorSequenceKeypoint.new(k[1], Color3.new(k[2], k[3], k[4])))
		end
		return ColorSequence.new(keypoints)
	elseif kind == "Font" then
		return Font.new(v[1], (Enum.FontWeight :: any)[v[2]], (Enum.FontStyle :: any)[v[3]])
	elseif kind == "PhysicalProperties" then
		return PhysicalProperties.new(v[1], v[2], v[3], v[4], v[5])
	elseif kind == "Content" then
		return if v == "" then Content.none else Content.fromUri(v)
	elseif kind == "Axes" then
		local axes: { Enum.Axis } = {}
		for _, axis in v do
			table.insert(axes, (Enum.Axis :: any)[axis])
		end
		return Axes.new(table.unpack(axes))
	elseif kind == "Faces" then
		local faces: { Enum.NormalId } = {}
		for _, face in v do
			table.insert(faces, (Enum.NormalId :: any)[face])
		end
		return Faces.new(table.unpack(faces))
	elseif kind == "Ray" then
		return Ray.new(Vector3.new(v[1], v[2], v[3]), Vector3.new(v[4], v[5], v[6]))
	elseif kind == "Attributes" then
		local out: { [string]: any } = {}
		for name, value in v do
			out[name] = Wire.decode(value)
		end
		return out
	elseif kind == "Tags" then
		return table.clone(v)
	end
	error(`unknown value type {tostring(kind)}`, 0)
end

return Wire
