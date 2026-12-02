--!strict
-- Generates tests/fixtures/refs/models/{BinTarget.rbxm,XmlTarget.rbxmx}.
-- Run from the repository root: `lune run tests/fixtures/refs/make.luau`

local fs = require("@lune/fs")
local roblox = require("@lune/roblox")

local OUT = "tests/fixtures/refs/models"
if not fs.isDir(OUT) then
	fs.writeDir(OUT)
end

local function makeModel(partName: string, rojoId: string): roblox.Instance
	local model = roblox.Instance.new("Model") :: any
	model.Name = "IgnoredModel"
	local part = roblox.Instance.new("Part") :: any
	part.Name = partName
	part.Anchored = true
	part:SetAttribute("Rojo_Id", rojoId)
	part.Parent = model
	model.PrimaryPart = part
	return model
end

fs.writeFile(`{OUT}/BinTarget.rbxm`, roblox.serializeModel({ makeModel("BinInnerPart", "bin-inner-part") }, false))
fs.writeFile(`{OUT}/XmlTarget.rbxmx`, roblox.serializeModel({ makeModel("XmlInnerPart", "xml-inner-part") }, true))
print("wrote BinTarget.rbxm and XmlTarget.rbxmx")
