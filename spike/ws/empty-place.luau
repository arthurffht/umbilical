--!strict
-- Writes a minimal place for the spikes: `lune run spike/ws/empty-place.luau build/empty.rbxl`.
local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local game = roblox.Instance.new("DataModel")
local baseplate = roblox.Instance.new("Part")
baseplate.Name = "Baseplate"
baseplate.Anchored = true
baseplate.Size = roblox.Vector3.new(256, 4, 256)
baseplate.Parent = game:GetService("Workspace")
fs.writeFile(process.args[1] or "build/empty.rbxl", roblox.serializePlace(game))
