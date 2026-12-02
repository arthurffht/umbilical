--!strict
-- The served tree: a snapshot whose instances carry stable ids, and the diff between two snapshots as a patch
-- (docs/protocol.md). Children are matched by name and class, in order; anything else is a removal plus an
-- addition (Studio cannot change an instance's class), so a branch switch or a deleted folder is an ordinary
-- diff.

local roblox = require("@lune/roblox")

local snapshotLib = require("./snapshot")
local values = require("./values")
local wire = require("./wire")

type Snapshot = snapshotLib.Snapshot

local tree = {}

local db = roblox.getReflectionDatabase()
local classPropsCache: { [string]: { string } } = {}
local classRefPropsCache: { [string]: { string } } = {}
local defaultInstanceCache: { [string]: roblox.Instance? } = {}
local missingDefaultCache: { [string]: boolean } = {}
local instancePropsCache: { [any]: { [string]: any } } = setmetatable({}, { __mode = "k" }) :: any
local instanceRefsCache: { [any]: { [string]: any } } = setmetatable({}, { __mode = "k" }) :: any

local function propertiesOf(className: string): { string }
	local cached = classPropsCache[className]
	if cached then
		return cached
	end
	local list: { string } = {}
	local refList: { string } = {}
	local current: string? = className
	while current do
		local class = db:GetClass(current)
		if not class then
			break
		end
		for propName, prop in class.Properties do
			if propName == "Name" or propName == "Parent" then
				continue
			end
			if table.find(prop.Tags, "NotScriptable") ~= nil or table.find(prop.Tags, "ReadOnly") ~= nil then
				continue
			end
			if prop.Datatype == "Ref" then
				table.insert(refList, propName)
			else
				table.insert(list, propName)
			end
		end
		current = class.Superclass
	end
	table.sort(list)
	table.sort(refList)
	classPropsCache[className] = list
	classRefPropsCache[className] = refList
	return list
end

local function refPropertiesOf(className: string): { string }
	if not classRefPropsCache[className] then
		propertiesOf(className)
	end
	return classRefPropsCache[className]
end

local function defaultInstance(className: string): roblox.Instance?
	if missingDefaultCache[className] then
		return nil
	end
	local cached = defaultInstanceCache[className]
	if cached then
		return cached
	end
	local ok, fresh = pcall(roblox.Instance.new, className)
	if ok then
		defaultInstanceCache[className] = fresh
		return fresh
	end
	missingDefaultCache[className] = true
	return nil
end

local function extractInstanceProperties(instance: roblox.Instance, className: string): { [string]: any }
	local cached = instancePropsCache[instance]
	if cached then
		return cached
	end
	local out: { [string]: any } = {}
	local def = defaultInstance(className)
	for _, propName in propertiesOf(className) do
		local ok, value = pcall(function()
			return (instance :: any)[propName]
		end)
		if not ok or value == nil or not wire.canEncode(value, propName) then
			continue
		end
		if def then
			local okDef, defValue = pcall(function()
				return (def :: any)[propName]
			end)
			if okDef and wire.equal(value, defValue) then
				continue
			end
		end
		out[propName] = value
	end
	local attrs = instance:GetAttributes()
	if next(attrs) ~= nil and wire.canEncode(attrs, values.ATTRIBUTES) then
		out[values.ATTRIBUTES] = attrs
	end
	local tags = instance:GetTags()
	if #tags > 0 then
		table.sort(tags)
		out[values.TAGS] = tags
	end
	instancePropsCache[instance] = out
	return out
end

local function extractInstanceRefs(instance: roblox.Instance, className: string): { [string]: any }
	local cached = instanceRefsCache[instance]
	if cached then
		return cached
	end
	local out: { [string]: any } = {}
	for _, propName in refPropertiesOf(className) do
		local ok, value = pcall(function()
			return (instance :: any)[propName]
		end)
		local valueKind: string = if ok then typeof(value) else ""
		if ok and valueKind == "Instance" then
			out[propName] = value
		end
	end
	instanceRefsCache[instance] = out
	return out
end

-- Effective properties of a snapshot node for serve: model instances contribute non-default scriptable
-- properties, attributes and tags; `node.properties` (from project/meta overrides) wins on top.
function tree.properties(node: Snapshot): { [string]: any }
	if not node.instance then
		return node.properties
	end
	local extracted = extractInstanceProperties(node.instance :: roblox.Instance, node.className)
	if next(node.properties) == nil then
		return extracted
	end
	local merged = table.clone(extracted)
	for name, value in node.properties do
		merged[name] = value
	end
	return merged
end

local function resolvedProperties(
	node: Snapshot,
	ids: { [Snapshot]: string },
	lookup: snapshotLib.RefLookup
): { [string]: any }
	local base = tree.properties(node)
	local instRefs = if node.instance
		then extractInstanceRefs(node.instance :: roblox.Instance, node.className)
		else nil :: { [string]: any }?
	local targetRefs = snapshotLib.targetRefs(node, lookup)
	local hasInstRef = instRefs ~= nil and next(instRefs :: any) ~= nil
	local hasTargetRef = next(targetRefs) ~= nil
	if not hasInstRef and not hasTargetRef then
		return base
	end
	local out = table.clone(base)
	if instRefs then
		for propName, targetInst in instRefs :: { [string]: any } do
			if node.properties[propName] == nil then
				local targetSnap = lookup.origToNode[targetInst]
				local targetId = if targetSnap then ids[targetSnap] else nil
				if targetId then
					out[propName] = wire.ref(targetId)
				end
			end
		end
	end
	for propName, targetSnap in targetRefs do
		local targetId = ids[targetSnap]
		if targetId then
			out[propName] = wire.ref(targetId)
		end
	end
	return out
end

-- Map of node -> (propName -> targetSnapshot) for every Ref property in `root` (internal model refs + Rojo_Target_*).
function tree.refTargets(root: Snapshot): { [Snapshot]: { [string]: Snapshot } }
	local lookup = snapshotLib.refLookup(root)
	local out: { [Snapshot]: { [string]: Snapshot } } = {}
	local function visit(node: Snapshot)
		local refs: { [string]: Snapshot } = {}
		if node.instance then
			for propName, targetInst in extractInstanceRefs(node.instance :: roblox.Instance, node.className) do
				if node.properties[propName] == nil then
					local targetSnap = lookup.origToNode[targetInst]
					if targetSnap then
						refs[propName] = targetSnap
					end
				end
			end
		end
		for propName, targetSnap in snapshotLib.targetRefs(node, lookup) do
			refs[propName] = targetSnap
		end
		if next(refs) ~= nil then
			out[node] = refs
		end
		for _, child in node.children do
			visit(child)
		end
	end
	visit(root)
	return out
end

export type Tree = {
	root: Snapshot,
	ids: { [Snapshot]: string },
	nextId: number,
}

export type Patch = {
	removed: { string },
	added: { { parentId: string, node: any } },
	updated: { { id: string, changed: { [string]: any }, reset: { string } } },
	-- Changed properties a plugin cannot set (NotScriptable), as "game.Workspace.Prop": not sent; the place file
	-- has to be rebuilt.
	unsyncable: { string },
}

local function newId(self: Tree): string
	self.nextId += 1
	return tostring(self.nextId)
end

local function assign(self: Tree, node: Snapshot, targetIds: { [Snapshot]: string }?)
	local map = targetIds or self.ids
	map[node] = newId(self)
	for _, child in node.children do
		assign(self, child, map)
	end
end

function tree.new(root: Snapshot): Tree
	local self: Tree = { root = root, ids = {}, nextId = 0 }
	assign(self, root)
	return self
end

local function encodeNodeWith(self: Tree, node: Snapshot, lookup: snapshotLib.RefLookup): { [string]: any }
	local properties: { [string]: any } = {}
	for name, value in resolvedProperties(node, self.ids, lookup) do
		if values.isScriptable(node.className, name) then
			properties[name] = wire.encode(value, name)
		end
	end
	local children = {}
	for _, child in node.children do
		table.insert(children, encodeNodeWith(self, child, lookup))
	end
	return {
		id = self.ids[node],
		name = node.name,
		className = node.className,
		properties = properties,
		children = children,
		ignoreUnknownInstances = if node.ignoreUnknownInstances then true else nil,
	}
end

-- A node and its subtree as sent to clients. The root of a DataModel project is "game". Properties a plugin cannot
-- set are left out (the place file built from the project already has them).
function tree.encodeNode(self: Tree, node: Snapshot): { [string]: any }
	return encodeNodeWith(self, node, snapshotLib.refLookup(self.root))
end

function tree.isEmpty(patch: Patch): boolean
	return #patch.removed == 0 and #patch.added == 0 and #patch.updated == 0
end

type PendingDiff = {
	id: string,
	old: Snapshot,
	new: Snapshot,
	where: string,
}

type PendingAdded = {
	parentId: string,
	node: Snapshot,
}

local function matchNode(
	self: Tree,
	old: Snapshot,
	new: Snapshot,
	ids: { [Snapshot]: string },
	pendingDiffs: { PendingDiff },
	pendingAdded: { PendingAdded },
	removed: { string },
	where: string
)
	local id = self.ids[old]
	ids[new] = id
	table.insert(pendingDiffs, { id = id, old = old, new = new, where = where })

	local buckets: { [string]: { Snapshot } } = {}
	for _, child in old.children do
		local key = child.name .. "\0" .. child.className
		local bucket = buckets[key]
		if not bucket then
			bucket = {}
			buckets[key] = bucket
		end
		table.insert(bucket, child)
	end
	for _, child in new.children do
		local bucket = buckets[child.name .. "\0" .. child.className]
		if bucket and #bucket > 0 then
			matchNode(
				self,
				table.remove(bucket, 1) :: Snapshot,
				child,
				ids,
				pendingDiffs,
				pendingAdded,
				removed,
				`{where}.{child.name}`
			)
		else
			assign(self, child, ids)
			table.insert(pendingAdded, { parentId = id, node = child })
		end
	end
	for _, child in old.children do
		local bucket = buckets[child.name .. "\0" .. child.className]
		if bucket and table.find(bucket, child) then
			table.insert(removed, self.ids[child])
		end
	end
end

-- Moves the tree to `newRoot` and returns the patch from the old one, or nil when the root itself changed
-- (name or class): then clients need a full sync.
function tree.update(self: Tree, newRoot: Snapshot): Patch?
	local old = self.root
	if old.name ~= newRoot.name or old.className ~= newRoot.className then
		self.root = newRoot
		self.ids = {}
		assign(self, newRoot)
		return nil
	end
	local patch: Patch = { removed = {}, added = {}, updated = {}, unsyncable = {} }
	local ids: { [Snapshot]: string } = {}
	local pendingDiffs: { PendingDiff } = {}
	local pendingAdded: { PendingAdded } = {}
	local rootLabel = if newRoot.className == "DataModel" then "game" else "ServerStorage." .. newRoot.name

	-- Pass 1: match existing nodes and assign ids to new ones so Refs can point anywhere in newRoot.
	matchNode(self, old, newRoot, ids, pendingDiffs, pendingAdded, patch.removed, rootLabel)

	-- Pass 2: resolve and diff properties (including Ref properties) with both id maps complete.
	local oldLookup = snapshotLib.refLookup(old)
	local newLookup = snapshotLib.refLookup(newRoot)
	for _, entry in pendingDiffs do
		local oldProps = resolvedProperties(entry.old, self.ids, oldLookup)
		local newProps = resolvedProperties(entry.new, ids, newLookup)
		local changed: { [string]: any } = {}
		local any = false
		for name, value in newProps do
			if not wire.equal(value, oldProps[name]) then
				if values.isScriptable(entry.new.className, name) then
					changed[name] = wire.encode(value, name)
					any = true
				else
					table.insert(patch.unsyncable, `{entry.where}.{name}`)
				end
			end
		end
		local reset: { string } = {}
		for name in oldProps do
			if newProps[name] == nil then
				if values.isScriptable(entry.new.className, name) then
					table.insert(reset, name)
				else
					table.insert(patch.unsyncable, `{entry.where}.{name}`)
				end
			end
		end
		table.sort(reset)
		if any or #reset > 0 then
			table.insert(patch.updated, { id = entry.id, changed = changed, reset = reset })
		end
	end

	self.ids = ids
	self.root = newRoot
	for _, addition in pendingAdded do
		table.insert(patch.added, {
			parentId = addition.parentId,
			node = encodeNodeWith(self, addition.node, newLookup),
		})
	end
	return patch
end

return tree
