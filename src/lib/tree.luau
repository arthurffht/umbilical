--!strict
-- The served tree: a snapshot whose instances carry stable ids, and the diff between two snapshots as a patch
-- (docs/reference/protocol.md). Children are matched by name and class, in order; anything else is a removal plus an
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

-- Marks a property that a new instance of the class cannot read (no default value): such reads fail, and a
-- failed read costs Lune about 18 µs against 3 µs for a successful one.
local NO_DEFAULT = table.freeze({})

type ClassPlan = {
	-- The properties serve may send, in order.
	names: { string },
	-- Each one's default value (nil when it is nil), or NO_DEFAULT.
	defaults: { [string]: any },
}

local classPlanCache: { [string]: ClassPlan } = {}

local function readProperty(instance: any, name: string): any
	return instance[name]
end

-- Reads the defaults of a class once, and leaves out properties whose type the wire cannot carry.
local function classPlan(className: string): ClassPlan
	local cached = classPlanCache[className]
	if cached then
		return cached
	end
	local def = defaultInstance(className)
	local names: { string } = {}
	local defaults: { [string]: any } = {}
	for _, propName in propertiesOf(className) do
		if propName == values.ATTRIBUTES or propName == values.TAGS then
			continue -- read with GetAttributes and GetTags
		end
		local ok, defValue = false, nil
		if def then
			ok, defValue = pcall(readProperty, def, propName)
		end
		if ok and defValue ~= nil and not wire.canEncode(defValue, propName) then
			continue -- the type of a property is fixed, so no instance's value could be sent either
		end
		table.insert(names, propName)
		defaults[propName] = if ok then defValue else NO_DEFAULT
	end
	local plan = { names = names, defaults = defaults }
	classPlanCache[className] = plan
	return plan
end

local function extractInstanceProperties(
	instance: roblox.Instance,
	className: string,
	source: snapshotLib.ModelSource?
): { [string]: any }
	local cached = instancePropsCache[instance]
	if cached then
		return cached
	end
	local out: { [string]: any } = {}
	local plan = classPlan(className)
	-- In a binary model every instance of a class has the same properties, so the first one tells which
	-- properties without a default the others have.
	local readable: { [string]: boolean }? = nil
	if source then
		readable = source.readable[className]
		if not readable then
			local probed: { [string]: boolean } = {}
			for _, propName in plan.names do
				if plan.defaults[propName] == NO_DEFAULT then
					probed[propName] = (pcall(readProperty, instance, propName))
				end
			end
			source.readable[className] = probed
			readable = probed
		end
	end
	for _, propName in plan.names do
		local default = plan.defaults[propName]
		if default == NO_DEFAULT and readable and not readable[propName] then
			continue
		end
		local ok, value = pcall(readProperty, instance, propName)
		if not ok or value == nil or not wire.canEncode(value, propName) then
			continue
		end
		if default ~= nil and default ~= NO_DEFAULT and wire.equal(value, default) then
			continue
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
	local extracted =
		extractInstanceProperties(node.instance :: roblox.Instance, node.className, node.modelSource)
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
	idNodes: { [string]: { Snapshot } },
	nodeEffectiveId: { [Snapshot]: string },
	origToNode: { [any]: Snapshot },
	targetRefNodes: { [Snapshot]: { [string]: string } },
	lastResolvedTargetIds: { [Snapshot]: { [string]: string? } },
	nodeWhere: { [Snapshot]: string },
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

local function nodeEffectiveIdAndTargets(node: Snapshot): (string?, { [string]: string }?)
	local id = node.refId
	local attrs = snapshotLib.effectiveAttributes(node)
	local targets: { [string]: string }? = nil
	if attrs then
		if attrs.Rojo_Id ~= nil and type(attrs.Rojo_Id) == "string" and utf8.len(attrs.Rojo_Id) ~= nil then
			id = attrs.Rojo_Id
		end
		for attrName, attrValue in attrs do
			if string.sub(attrName, 1, 12) == "Rojo_Target_" then
				local propName = string.sub(attrName, 13)
				if propName ~= "" and type(attrValue) == "string" and utf8.len(attrValue) ~= nil then
					if not targets then
						targets = {}
					end
					(targets :: { [string]: string })[propName] = attrValue
				end
			end
		end
	end
	return id, targets
end

local function makeIdProxy(idNodes: { [string]: { Snapshot } }): { [string]: Snapshot }
	return setmetatable({}, {
		__index = function(_: any, id: string): Snapshot?
			local list = idNodes[id]
			return if list and #list == 1 then list[1] else nil
		end,
	}) :: any
end

local function makeRefLookup(self: Tree): snapshotLib.RefLookup
	return {
		idToNode = makeIdProxy(self.idNodes),
		duplicates = {},
		origToNode = self.origToNode,
	}
end

local function registerNodeRefMeta(
	self: Tree,
	node: Snapshot,
	where: string,
	dirtyRefIds: { [string]: boolean }?
)
	self.nodeWhere[node] = where
	if node.instance then
		self.origToNode[node.instance] = node
	end
	local effId, targets = nodeEffectiveIdAndTargets(node)
	if effId then
		self.nodeEffectiveId[node] = effId
		local list = self.idNodes[effId]
		if not list then
			list = {}
			self.idNodes[effId] = list
		end
		table.insert(list, node)
		if dirtyRefIds then
			dirtyRefIds[effId] = true
		end
	end
	if targets then
		self.targetRefNodes[node] = targets
	end
end

local function unregisterNodeRefMeta(self: Tree, node: Snapshot, dirtyRefIds: { [string]: boolean }?)
	self.nodeWhere[node] = nil
	if node.instance and self.origToNode[node.instance] == node then
		self.origToNode[node.instance] = nil
	end
	local effId = self.nodeEffectiveId[node]
	if effId then
		self.nodeEffectiveId[node] = nil
		local list = self.idNodes[effId]
		if list then
			local idx = table.find(list, node)
			if idx then
				table.remove(list, idx)
			end
			if #list == 0 then
				self.idNodes[effId] = nil
			end
		end
		if dirtyRefIds then
			dirtyRefIds[effId] = true
		end
	end
	self.targetRefNodes[node] = nil
	self.lastResolvedTargetIds[node] = nil
end

local function assignAndRegister(
	self: Tree,
	node: Snapshot,
	where: string,
	dirtyRefIds: { [string]: boolean }?,
	addedCollector: { Snapshot }?
)
	self.ids[node] = newId(self)
	registerNodeRefMeta(self, node, where, dirtyRefIds)
	if addedCollector then
		table.insert(addedCollector, node)
	end
	for _, child in node.children do
		assignAndRegister(self, child, `{where}.{child.name}`, dirtyRefIds, addedCollector)
	end
end

local function unregisterSubtree(self: Tree, node: Snapshot, dirtyRefIds: { [string]: boolean }?)
	self.ids[node] = nil
	unregisterNodeRefMeta(self, node, dirtyRefIds)
	for _, child in node.children do
		unregisterSubtree(self, child, dirtyRefIds)
	end
end

local function recordLastResolvedTargets(self: Tree, node: Snapshot, idProxy: { [string]: Snapshot })
	local targets = self.targetRefNodes[node]
	if not targets then
		self.lastResolvedTargetIds[node] = nil
		return
	end
	local resolved: { [string]: string? } = {}
	for propName, targetIdStr in targets do
		local targetSnap = idProxy[targetIdStr]
		resolved[propName] = if targetSnap then self.ids[targetSnap] else nil
	end
	self.lastResolvedTargetIds[node] = resolved
end

function tree.new(root: Snapshot): Tree
	local self: Tree = {
		root = root,
		ids = {},
		nextId = 0,
		idNodes = {},
		nodeEffectiveId = {},
		origToNode = {},
		targetRefNodes = {},
		lastResolvedTargetIds = {},
		nodeWhere = {},
	}
	local rootLabel = if root.className == "DataModel" then "game" else "ServerStorage." .. root.name
	assignAndRegister(self, root, rootLabel, nil, nil)
	local idProxy = makeIdProxy(self.idNodes)
	for targetNode in self.targetRefNodes do
		recordLastResolvedTargets(self, targetNode, idProxy)
	end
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
	return encodeNodeWith(self, node, makeRefLookup(self))
end

function tree.isEmpty(patch: Patch): boolean
	return #patch.removed == 0 and #patch.added == 0 and #patch.updated == 0
end

type PendingDiff = {
	id: string,
	old: Snapshot,
	new: Snapshot,
	where: string,
	oldProps: { [string]: any }?,
}

type PendingAdded = {
	parentId: string,
	node: Snapshot,
	where: string,
}

local function matchNode(
	self: Tree,
	old: Snapshot,
	new: Snapshot,
	pendingDiffs: { PendingDiff },
	pendingAdded: { PendingAdded },
	removedNodes: { Snapshot },
	removedIds: { string },
	where: string
)
	if old == new then
		return
	end
	local id = self.ids[old]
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
				pendingDiffs,
				pendingAdded,
				removedNodes,
				removedIds,
				`{where}.{child.name}`
			)
		else
			table.insert(pendingAdded, { parentId = id, node = child, where = `{where}.{child.name}` })
		end
	end
	for _, child in old.children do
		local bucket = buckets[child.name .. "\0" .. child.className]
		if bucket and table.find(bucket, child) then
			table.insert(removedIds, self.ids[child])
			table.insert(removedNodes, child)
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
		self.idNodes = {}
		self.nodeEffectiveId = {}
		self.origToNode = {}
		self.targetRefNodes = {}
		self.lastResolvedTargetIds = {}
		self.nodeWhere = {}
		local rootLabel = if newRoot.className == "DataModel"
			then "game"
			else "ServerStorage." .. newRoot.name
		assignAndRegister(self, newRoot, rootLabel, nil, nil)
		local idProxy = makeIdProxy(self.idNodes)
		for targetNode in self.targetRefNodes do
			recordLastResolvedTargets(self, targetNode, idProxy)
		end
		return nil
	end
	local patch: Patch = { removed = {}, added = {}, updated = {}, unsyncable = {} }
	local pendingDiffs: { PendingDiff } = {}
	local pendingAdded: { PendingAdded } = {}
	local removedNodes: { Snapshot } = {}
	local rootLabel = if newRoot.className == "DataModel" then "game" else "ServerStorage." .. newRoot.name

	-- Pass 1: match changed/replaced nodes; identical subtrees (old == new) are skipped in O(1).
	matchNode(self, old, newRoot, pendingDiffs, pendingAdded, removedNodes, patch.removed, rootLabel)

	-- Resolve old properties for changed pendingDiffs before mutating self.ids / ref maps.
	local oldLookup = makeRefLookup(self)
	for _, entry in pendingDiffs do
		local sameShallow = entry.old.properties == entry.new.properties
			and entry.old.instance == entry.new.instance
			and self.targetRefNodes[entry.old] == nil
			and entry.old.refId == entry.new.refId
		if not sameShallow then
			entry.oldProps = resolvedProperties(entry.old, self.ids, oldLookup)
		end
	end

	-- Update ref maps and ids for removed, replaced, and added subtrees.
	local dirtyRefIds: { [string]: boolean } = {}
	for _, rem in removedNodes do
		unregisterSubtree(self, rem, dirtyRefIds)
	end
	for _, entry in pendingDiffs do
		local oldEff = self.nodeEffectiveId[entry.old]
		self.ids[entry.old] = nil
		self.ids[entry.new] = entry.id
		unregisterNodeRefMeta(self, entry.old, nil)
		registerNodeRefMeta(self, entry.new, entry.where, nil)
		local newEff = self.nodeEffectiveId[entry.new]
		if oldEff ~= newEff then
			if oldEff then
				dirtyRefIds[oldEff] = true
			end
			if newEff then
				dirtyRefIds[newEff] = true
			end
		end
	end
	local newlyAddedAll: { Snapshot } = {}
	for _, addition in pendingAdded do
		assignAndRegister(self, addition.node, addition.where, dirtyRefIds, newlyAddedAll)
	end

	-- Pass 2: diff properties with new ids and ref maps complete.
	local newLookup = makeRefLookup(self)
	local diffedIds: { [string]: boolean } = {}
	for _, entry in pendingDiffs do
		diffedIds[entry.id] = true
		if entry.oldProps == nil and self.targetRefNodes[entry.new] == nil then
			continue
		end
		local oldProps = entry.oldProps :: { [string]: any }
		local newProps = resolvedProperties(entry.new, self.ids, newLookup)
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
		recordLastResolvedTargets(self, entry.new, newLookup.idToNode)
	end

	-- Re-check any unchanged node whose Rojo_Target_* references an id touched in this update.
	if next(dirtyRefIds) ~= nil then
		for targetNode, targets in self.targetRefNodes do
			local targetTreeId = self.ids[targetNode]
			if not targetTreeId or diffedIds[targetTreeId] then
				continue
			end
			local touchesDirty = false
			for _, targetIdStr in targets do
				if dirtyRefIds[targetIdStr] then
					touchesDirty = true
					break
				end
			end
			if not touchesDirty then
				continue
			end
			local prev = self.lastResolvedTargetIds[targetNode] or {}
			local changed: { [string]: any } = {}
			local reset: { string } = {}
			local any = false
			local where = self.nodeWhere[targetNode] or targetNode.name
			for propName, targetIdStr in targets do
				local targetSnap = newLookup.idToNode[targetIdStr]
				local newTargetTreeId = if targetSnap then self.ids[targetSnap] else nil
				if newTargetTreeId ~= prev[propName] then
					if values.isScriptable(targetNode.className, propName) then
						if newTargetTreeId then
							changed[propName] = wire.ref(newTargetTreeId)
							any = true
						else
							local fallback = tree.properties(targetNode)[propName]
							if fallback ~= nil then
								changed[propName] = wire.encode(fallback, propName)
								any = true
							else
								table.insert(reset, propName)
							end
						end
					else
						table.insert(patch.unsyncable, `{where}.{propName}`)
					end
				end
			end
			if any or #reset > 0 then
				table.sort(reset)
				table.insert(patch.updated, { id = targetTreeId, changed = changed, reset = reset })
			end
			recordLastResolvedTargets(self, targetNode, newLookup.idToNode)
		end
	end

	self.root = newRoot
	for _, addition in pendingAdded do
		table.insert(patch.added, {
			parentId = addition.parentId,
			node = encodeNodeWith(self, addition.node, newLookup),
		})
	end
	for _, addedNode in newlyAddedAll do
		if self.targetRefNodes[addedNode] then
			recordLastResolvedTargets(self, addedNode, newLookup.idToNode)
		end
	end
	return patch
end

return tree
