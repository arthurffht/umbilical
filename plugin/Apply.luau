--!strict
-- Applies the server's tree to the open place (docs/reference/protocol.md). A `sync` hydrates: each node is matched to an
-- existing child with the same name and class (created when missing) and unknown children are destroyed unless the
-- node has ignoreUnknownInstances. A `patch` removes, adds and updates by id. Every failure is collected and sent
-- back in the ack; nothing stops at the first error.

local ChangeHistoryService = game:GetService("ChangeHistoryService")
local CollectionService = game:GetService("CollectionService")
local ScriptEditorService = game:GetService("ScriptEditorService")

local Wire = require(script.Parent.Wire)

local Apply = {}

export type Mount = "game" | "ServerStorage"

export type Node = {
	id: string,
	name: string,
	className: string,
	properties: { [string]: any },
	children: { Node },
	ignoreUnknownInstances: boolean?,
}

type PendingRef = {
	instance: Instance,
	name: string,
	targetId: string,
}

type ApplyBudget = {
	processed: number,
	lastYield: number,
}

local YIELD_CHECK_INTERVAL = 64
local YIELD_BUDGET_SECONDS = 0.015

-- id -> instance, for the current session.
local instances: { [string]: Instance } = {}
-- Root instance mounted under ServerStorage when serving a model project.
local mountedRoot: Instance? = nil
-- One fresh instance per class, to read default values for `reset`.
local defaults: { [string]: Instance | false } = {}

local function pathOf(instance: Instance): string
	return instance:GetFullName()
end

local function errorPath(instance: Instance, pathHint: string?): string
	if instance.Parent ~= nil or instance == game then
		return pathOf(instance)
	end
	return pathHint or pathOf(instance)
end

local function isAlive(instance: Instance): boolean
	return instance == game or instance:IsDescendantOf(game)
end

local function maybeYield(budget: ApplyBudget)
	budget.processed += 1
	if budget.processed % YIELD_CHECK_INTERVAL == 0 then
		if os.clock() - budget.lastYield >= YIELD_BUDGET_SECONDS then
			task.wait()
			budget.lastYield = os.clock()
		end
	end
end

local serviceCache: { [string]: boolean } = {}
local creatableCache: { [string]: boolean } = {}

-- A service cannot be created with Instance.new; GetService creates it if it does not exist yet.
local function isService(className: string): boolean
	local cached = serviceCache[className]
	if cached ~= nil then
		return cached
	end
	local result = false
	local okFind, found = pcall(function()
		return game:FindService(className)
	end)
	if okFind and found then
		result = true
	elseif not pcall(Instance.new, className :: any) then
		result = pcall(function()
			return game:GetService(className :: any)
		end)
	end
	serviceCache[className] = result
	return result
end

local function canCreate(className: string): boolean
	local cached = creatableCache[className]
	if cached ~= nil then
		return cached
	end
	local ok, inst = pcall(Instance.new, className :: any)
	if ok and inst then
		pcall(inst.Destroy, inst)
	end
	creatableCache[className] = ok
	return ok
end

-- Never destroyed as an unknown child: the DataModel, services, what cannot be created again, and the Workspace's
-- current camera (Studio would recreate it elsewhere, moving the view: rojo#981).
local function isPersistent(instance: Instance): boolean
	return instance == game
		or instance.Parent == game
		or instance == workspace.CurrentCamera
		or isService(instance.ClassName)
		or not canCreate(instance.ClassName)
end

local function setSource(instance: Instance, source: string)
	local document = ScriptEditorService:FindScriptDocument(instance :: any)
	if document then
		-- An open editor keeps its own copy; this updates it and the script together.
		ScriptEditorService:UpdateSourceAsync(instance :: any, function()
			return source
		end)
	else
		(instance :: any).Source = source
	end
end

local function setAttributes(instance: Instance, attributes: { [string]: any })
	for name in instance:GetAttributes() do
		if attributes[name] == nil then
			-- Preserve Umbilical* place control attributes (e.g. UmbilicalPort, UmbilicalDisableSync) on Workspace.
			if instance == workspace and string.sub(name, 1, 9) == "Umbilical" then
				continue
			end
			instance:SetAttribute(name, nil)
		end
	end
	for name, value in attributes do
		if instance:GetAttribute(name) ~= value then
			instance:SetAttribute(name, value)
		end
	end
end

local function setTags(instance: Instance, tags: { string })
	local wanted: { [string]: boolean } = {}
	for _, tag in tags do
		wanted[tag] = true
	end
	for _, tag in CollectionService:GetTags(instance) do
		if not wanted[tag] then
			instance:RemoveTag(tag)
		end
	end
	for tag in wanted do
		if not instance:HasTag(tag) then
			instance:AddTag(tag)
		end
	end
end

local function setProperty(
	instance: Instance,
	name: string,
	value: any,
	errors: { string },
	pathHint: string?
)
	local ok, err = pcall(function()
		if name == "Attributes" then
			setAttributes(instance, value)
		elseif name == "Tags" then
			setTags(instance, value)
		elseif name == "Source" then
			if (instance :: any).Source ~= value then
				setSource(instance, value)
			end
		elseif (instance :: any)[name] ~= value then
			(instance :: any)[name] = value
		end
	end)
	if not ok then
		table.insert(errors, `{errorPath(instance, pathHint)}: cannot set {name}: {err}`)
	end
end

local function setProperties(
	instance: Instance,
	properties: { [string]: any },
	errors: { string },
	pendingRefs: { PendingRef },
	pathHint: string?
)
	for name, encoded in properties do
		if type(encoded) == "table" then
			local kind, v = next(encoded)
			if kind == nil then
				-- e.g. { "Ref": null } decoded from JSON as an empty table.
				setProperty(instance, name, nil, errors, pathHint)
				continue
			elseif kind == "Ref" then
				if type(v) == "string" then
					table.insert(pendingRefs, { instance = instance, name = name, targetId = v })
				else
					setProperty(instance, name, nil, errors, pathHint)
				end
				continue
			end
		end
		local ok, value = pcall(Wire.decode, encoded)
		if ok then
			setProperty(instance, name, value, errors, pathHint)
		else
			table.insert(errors, `{errorPath(instance, pathHint)}: cannot decode {name}: {value}`)
		end
	end
end

local function applyPendingRefs(pendingRefs: { PendingRef }, errors: { string })
	for _, entry in pendingRefs do
		if not isAlive(entry.instance) then
			continue
		end
		local target = instances[entry.targetId]
		if target and isAlive(target) then
			setProperty(entry.instance, entry.name, target, errors)
		else
			table.insert(
				errors,
				`{pathOf(entry.instance)}: cannot set {entry.name}: unknown target {entry.targetId}`
			)
		end
	end
end

local function resetProperty(instance: Instance, name: string, errors: { string })
	if name == "Attributes" then
		setProperty(instance, name, {}, errors)
		return
	elseif name == "Tags" then
		setProperty(instance, name, {}, errors)
		return
	end
	local okReset = pcall(function()
		(instance :: any):ResetPropertyToDefault(name)
	end)
	if okReset then
		return
	end
	local className = instance.ClassName
	if defaults[className] == nil then
		local ok, fresh = pcall(Instance.new, className :: any)
		defaults[className] = if ok then fresh else false
	end
	local fresh = defaults[className]
	if not fresh then
		table.insert(errors, `{pathOf(instance)}: cannot reset {name} (no default for {className})`)
		return
	end
	setProperty(instance, name, (fresh :: any)[name], errors)
end

local function forget(instance: Instance)
	for id, known in instances do
		if known == instance or known:IsDescendantOf(instance) then
			instances[id] = nil
		end
	end
end

local function removeManaged(instance: Instance, managedSet: { [Instance]: boolean }, errors: { string })
	if not isAlive(instance) then
		return
	end
	if isPersistent(instance) then
		for _, child in instance:GetChildren() do
			if managedSet[child] then
				removeManaged(child, managedSet, errors)
			end
		end
		return
	end
	local ok, err = pcall(instance.Destroy, instance)
	if not ok then
		table.insert(errors, `{pathOf(instance)}: cannot remove: {err}`)
	end
end

local hydrate: (
	node: Node,
	instance: Instance,
	errors: { string },
	pendingRefs: { PendingRef },
	budget: ApplyBudget
) -> ()

local function findSingletonChild(parent: Instance, name: string, className: string): Instance?
	local byClass: Instance? = nil
	for _, child in parent:GetChildren() do
		if child.ClassName == className then
			if child.Name == name then
				return child
			end
			byClass = byClass or child
		end
	end
	return byClass
end

local function create(
	node: Node,
	parent: Instance,
	errors: { string },
	pendingRefs: { PendingRef },
	budget: ApplyBudget,
	parentPath: string?
): Instance?
	maybeYield(budget)
	local intendedPath = if parent == game
		then node.name
		elseif parentPath then `{parentPath}.{node.name}`
		else `{pathOf(parent)}.{node.name}`
	if parent == game and isService(node.className) then
		local service = game:GetService(node.className :: any)
		hydrate(node, service, errors, pendingRefs, budget)
		return service
	end
	if not canCreate(node.className) then
		local existing = findSingletonChild(parent, node.name, node.className)
		if existing then
			if existing.Name ~= node.name then
				pcall(function()
					existing.Name = node.name
				end)
			end
			hydrate(node, existing, errors, pendingRefs, budget)
			return existing
		end
		table.insert(errors, `{intendedPath}: cannot create a {node.className} (singleton not found)`)
		return nil
	end
	local ok, result = pcall(Instance.new, node.className :: any)
	if not ok then
		table.insert(errors, `{intendedPath}: cannot create a {node.className}: {result}`)
		return nil
	end
	local instance: Instance = result
	instance.Name = node.name
	instances[node.id] = instance
	setProperties(instance, node.properties, errors, pendingRefs, intendedPath)
	for _, child in node.children do
		create(child, instance, errors, pendingRefs, budget, intendedPath)
	end
	if instance.Parent ~= parent then
		local okParent, err = pcall(function()
			instance.Parent = parent
		end)
		if not okParent then
			forget(instance)
			pcall(instance.Destroy, instance)
			table.insert(errors, `{intendedPath}: cannot parent: {err}`)
			return nil
		end
	end
	return instance
end

hydrate = function(
	node: Node,
	instance: Instance,
	errors: { string },
	pendingRefs: { PendingRef },
	budget: ApplyBudget
)
	maybeYield(budget)
	instances[node.id] = instance
	setProperties(instance, node.properties, errors, pendingRefs)

	local existing: { [string]: { Instance } } = {}
	for _, child in instance:GetChildren() do
		local key = child.Name .. "\0" .. child.ClassName
		local bucket = existing[key]
		if not bucket then
			bucket = {}
			existing[key] = bucket
		end
		table.insert(bucket, child)
	end
	for _, childNode in node.children do
		local bucket = existing[childNode.name .. "\0" .. childNode.className]
		if bucket and #bucket > 0 then
			hydrate(childNode, table.remove(bucket, 1) :: Instance, errors, pendingRefs, budget)
		elseif instance == game and isService(childNode.className) then
			-- A service with another name than its class, or one that does not exist yet.
			hydrate(childNode, game:GetService(childNode.className :: any), errors, pendingRefs, budget)
		else
			create(childNode, instance, errors, pendingRefs, budget)
		end
	end
	if not node.ignoreUnknownInstances then
		for _, bucket in existing do
			for _, unknown in bucket do
				if isPersistent(unknown) then
					continue
				end
				local ok, err = pcall(unknown.Destroy, unknown)
				if not ok then
					table.insert(errors, `{pathOf(unknown)}: cannot remove: {err}`)
				end
			end
		end
	end
end

local function beginRecording(label: string): string?
	local ok, recording = pcall(function()
		return ChangeHistoryService:TryBeginRecording("UmbilicalSync", label)
	end)
	return if ok and type(recording) == "string" then recording else nil
end

local function finishRecording(recording: string?)
	if not recording then
		return
	end
	pcall(function()
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end)
end

-- The whole tree. Returns the errors.
function Apply.sync(root: Node, mount: Mount?): { string }
	local errors: { string } = {}
	local pendingRefs: { PendingRef } = {}
	local budget: ApplyBudget = { processed = 0, lastYield = os.clock() }
	local recording = beginRecording("Umbilical Sync")
	instances = {}
	if mountedRoot and mountedRoot.Parent then
		pcall(mountedRoot.Destroy, mountedRoot)
	end
	mountedRoot = nil
	if mount == "ServerStorage" then
		local serverStorage = game:GetService("ServerStorage")
		for _, child in serverStorage:GetChildren() do
			if child.Name == root.name then
				local ok, err = pcall(child.Destroy, child)
				if not ok then
					table.insert(errors, `{pathOf(child)}: cannot replace: {err}`)
				end
			end
		end
		mountedRoot = create(root, serverStorage, errors, pendingRefs, budget)
	else
		hydrate(root, game, errors, pendingRefs, budget)
	end
	applyPendingRefs(pendingRefs, errors)
	finishRecording(recording)
	return errors
end

-- One patch. Returns the errors.
function Apply.patch(message: any): { string }
	local errors: { string } = {}
	local pendingRefs: { PendingRef } = {}
	local budget: ApplyBudget = { processed = 0, lastYield = os.clock() }
	local recording = beginRecording("Umbilical Patch")
	for _, id in message.removed do
		maybeYield(budget)
		local instance = instances[id]
		if instance then
			local managedSet: { [Instance]: boolean } = {}
			for _, known in instances do
				if known == instance or known:IsDescendantOf(instance) then
					managedSet[known] = true
				end
			end
			forget(instance)
			removeManaged(instance, managedSet, errors)
		end
	end
	for _, addition in message.added do
		local parent = instances[addition.parentId]
		if parent and isAlive(parent) then
			create(addition.node, parent, errors, pendingRefs, budget)
		elseif parent then
			forget(parent)
			table.insert(
				errors,
				`cannot add {addition.node.name}: parent {addition.parentId} was removed from Studio`
			)
		else
			table.insert(errors, `cannot add {addition.node.name}: unknown parent {addition.parentId}`)
		end
	end
	for _, update in message.updated do
		maybeYield(budget)
		local instance = instances[update.id]
		if instance and isAlive(instance) then
			setProperties(instance, update.changed, errors, pendingRefs)
			for _, name in update.reset do
				resetProperty(instance, name, errors)
			end
		elseif instance then
			forget(instance)
			table.insert(errors, `cannot update {update.id}: instance was removed from Studio`)
		else
			table.insert(errors, `cannot update {update.id}: unknown instance`)
		end
	end
	applyPendingRefs(pendingRefs, errors)
	finishRecording(recording)
	return errors
end

function Apply.count(): number
	local n = 0
	for _ in instances do
		n += 1
	end
	return n
end

function Apply.pathForId(id: string): string?
	local inst = instances[id]
	if inst and isAlive(inst) then
		return inst:GetFullName()
	end
	return nil
end

function Apply.idOf(instance: Instance): string?
	for id, known in instances do
		if known == instance then
			return id
		end
	end
	return nil
end

function Apply.cleanup()
	instances = {}
	mountedRoot = nil
	for _, inst in defaults do
		if typeof(inst) == "Instance" then
			pcall(inst.Destroy, inst)
		end
	end
	defaults = {}
end

return Apply
