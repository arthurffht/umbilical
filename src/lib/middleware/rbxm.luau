--!strict
-- Binary (.rbxm) and XML (.rbxmx) model file middlewares (Rojo 7.7, src/snapshot_middleware/rbxm.rs and rbxmx.rs).
-- Each file must hold one top-level instance, whose snapshot name comes from the file name. The Lune instances
-- are kept on each snapshot node so `build` preserves every property and internal Ref, while `sourcemap` and
-- `serve` see the full child hierarchy.

local fs = require("@lune/fs")
local roblox = require("@lune/roblox")

local pathLib = require("../path")
local common = require("./common")

type Context = common.Context
type Snapshot = common.Snapshot

local rbxm = {}

local function fromInstance(instance: roblox.Instance, name: string, relevantPaths: { string }): Snapshot
	local node = common.new(name, instance.ClassName, relevantPaths)
	node.instance = instance
	for _, child in instance:GetChildren() do
		table.insert(node.children, fromInstance(child, child.Name, {}))
	end
	return node
end

local function snapshotModel(filePath: string, name: string, kind: "rbxm" | "rbxmx"): Snapshot?
	local contents = fs.readFile(filePath)
	local ok, roots = pcall(roblox.deserializeModel, contents)
	if not ok then
		common.fail(`Malformed {kind} file: {pathLib.display(filePath)}: {roots}`)
	end
	if #roots ~= 1 then
		common.fail(
			`Rojo currently only supports model files with one top-level instance.\n\nCheck the model file at path {pathLib.display(
				filePath
			)}`
		)
	end
	return fromInstance(roots[1], name, { filePath })
end

function rbxm.rbxm(_context: Context, filePath: string, name: string): Snapshot?
	return snapshotModel(filePath, name, "rbxm")
end

function rbxm.rbxmx(_context: Context, filePath: string, name: string): Snapshot?
	return snapshotModel(filePath, name, "rbxmx")
end

return rbxm
