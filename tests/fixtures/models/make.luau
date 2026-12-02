--!strict
-- Generates tests/fixtures/models/src/{Binary.rbxm,Xml.rbxmx} for parity and serve tests.
-- Run from the repository root: `lune run tests/fixtures/models/make.luau`

local fs = require("@lune/fs")
local roblox = require("@lune/roblox")

local R = roblox :: any
local OUT = "tests/fixtures/models/src"

if not fs.isDir(OUT) then
	fs.writeDir(OUT)
end

local function buildBinary(): roblox.Instance
	local model = roblox.Instance.new("Model") :: any
	model.Name = "IgnoredBinaryName"
	model:SetAttribute("Version", 2)
	model:SetAttribute("Active", true)
	model:AddTag("FixtureModel")

	local body = roblox.Instance.new("Part") :: any
	body.Name = "Body"
	body.Size = R.Vector3.new(6, 2, 4)
	body.CFrame = R.CFrame.new(1, 2, 3) * R.CFrame.Angles(0, math.pi / 2, 0)
	body.Color = R.Color3.fromRGB(255, 128, 0)
	body.Material = R.Enum.Material.Neon
	body.Anchored = true
	body.Transparency = 0.25
	body.CustomPhysicalProperties = R.PhysicalProperties.new(2, 0.5, 0.1, 1, 1)
	body:SetAttribute("Label", "Chassis")
	body:SetAttribute("Offset", R.Vector2.new(1, -2))
	body:SetAttribute("Tint", R.Color3.new(0.25, 0.5, 1))
	body:SetAttribute("Pad", R.UDim.new(0.5, 8))
	body:SetAttribute("Box", R.UDim2.new(0.5, 8, 1, -4))
	body:SetAttribute("Range", R.NumberRange.new(1, 5))
	body:SetAttribute("Area", R.Rect.new(0, 0, 10, 20))
	body:SetAttribute("Brick", R.BrickColor.new(194))
	body:SetAttribute(
		"Curve",
		R.NumberSequence.new({
			R.NumberSequenceKeypoint.new(0, 1, 0),
			R.NumberSequenceKeypoint.new(1, 0, 0.5),
		})
	)
	body:SetAttribute(
		"Fade",
		R.ColorSequence.new({
			R.ColorSequenceKeypoint.new(0, R.Color3.new(1, 0, 0)),
			R.ColorSequenceKeypoint.new(1, R.Color3.new(0, 0, 1)),
		})
	)
	body:SetAttribute(
		"StyleFont",
		R.Font.new(
			"rbxasset://fonts/families/GothamSSm.json",
			R.Enum.FontWeight.Bold,
			R.Enum.FontStyle.Italic
		)
	)
	body:AddTag("Breakable")
	body:AddTag("Interactive")
	body.Parent = model

	local mount = roblox.Instance.new("Attachment") :: any
	mount.Name = "Mount"
	mount.CFrame = R.CFrame.new(0, 1, 0)
	mount.Parent = body

	local behavior = roblox.Instance.new("ModuleScript") :: any
	behavior.Name = "Behavior"
	behavior.Source = "return { kind = 'Binary' }\n"
	behavior.Parent = body

	local wheel = roblox.Instance.new("Part") :: any
	wheel.Name = "Wheel"
	wheel.Shape = R.Enum.PartType.Cylinder
	wheel.Size = R.Vector3.new(1, 3, 3)
	wheel.CFrame = R.CFrame.new(5, 1, 3)
	wheel.Anchored = false
	wheel.Parent = model

	local weld = roblox.Instance.new("WeldConstraint") :: any
	weld.Name = "AxleWeld"
	weld.Part0 = body
	weld.Part1 = wheel
	weld.Parent = body

	local ptr = roblox.Instance.new("ObjectValue") :: any
	ptr.Name = "WheelRef"
	ptr.Value = wheel
	ptr.Parent = model

	model.PrimaryPart = body

	local gui = roblox.Instance.new("BillboardGui") :: any
	gui.Name = "TagGui"
	gui.Size = R.UDim2.new(0, 120, 0, 40)
	gui.StudsOffset = R.Vector3.new(0, 3, 0)
	gui.Adornee = body
	gui.Parent = model

	local label = roblox.Instance.new("TextLabel") :: any
	label.Name = "Title"
	label.Size = R.UDim2.new(1, 0, 1, 0)
	label.Text = "Vehicle"
	label.TextColor3 = R.Color3.new(1, 1, 1)
	label.FontFace = R.Font.new(
		"rbxasset://fonts/families/GothamSSm.json",
		R.Enum.FontWeight.Bold,
		R.Enum.FontStyle.Normal
	)
	label.Parent = gui

	local sound = roblox.Instance.new("Sound") :: any
	sound.Name = "Engine"
	sound.Volume = 0.75
	sound.Looped = true
	sound.PlaybackSpeed = 1.25
	sound.RollOffMode = R.Enum.RollOffMode.Linear
	sound.PlaybackRegion = R.NumberRange.new(0.5, 4.5)
	sound.Parent = body

	return model
end

local function buildXml(): roblox.Instance
	local container = roblox.Instance.new("Folder") :: any
	container.Name = "IgnoredXmlName"
	container:SetAttribute("Format", "xml")
	container:SetAttribute("Count", 3)
	container:AddTag("XmlRoot")

	local rig = roblox.Instance.new("Model") :: any
	rig.Name = "Rig"
	rig.Parent = container

	local base = roblox.Instance.new("Part") :: any
	base.Name = "Base"
	base.Size = R.Vector3.new(8, 1, 8)
	base.CFrame = R.CFrame.new(-4, 0.5, 2)
	base.Color = R.Color3.fromRGB(40, 180, 99)
	base.Material = R.Enum.Material.SmoothPlastic
	base.Anchored = true
	base:SetAttribute("Up", R.Vector3.new(0, 1, 0))
	base:AddTag("AnchorPart")
	base.Parent = rig

	local cap = roblox.Instance.new("Part") :: any
	cap.Name = "Cap"
	cap.Size = R.Vector3.new(2, 2, 2)
	cap.CFrame = R.CFrame.new(-4, 2, 2)
	cap.Transparency = 0.5
	cap.Parent = rig

	local weld = roblox.Instance.new("WeldConstraint") :: any
	weld.Name = "CapWeld"
	weld.Part0 = base
	weld.Part1 = cap
	weld.Parent = base

	rig.PrimaryPart = base

	local scriptNode = roblox.Instance.new("ModuleScript") :: any
	scriptNode.Name = "Spec"
	scriptNode.Source = "return { format = 'rbxmx', version = 1 }\n"
	scriptNode.Parent = container

	local val = roblox.Instance.new("StringValue") :: any
	val.Name = "Greeting"
	val.Value = "Olá"
	val.Parent = container

	local objVal = roblox.Instance.new("ObjectValue") :: any
	objVal.Name = "BasePointer"
	objVal.Value = base
	objVal.Parent = container

	return container
end

fs.writeFile(`{OUT}/Binary.rbxm`, roblox.serializeModel({ buildBinary() }, false))
fs.writeFile(`{OUT}/Xml.rbxmx`, roblox.serializeModel({ buildXml() }, true))
print("wrote Binary.rbxm and Xml.rbxmx")
