--!strict
-- Applies the server's tree to the open place (docs/protocol.md). A `sync` hydrates: each node is matched to an
-- existing child with the same name and class (created when missing) and unknown children are destroyed unless the
-- node has ignoreUnknownInstances. A `patch` removes, adds and updates by id. Every failure is collected and sent
-- back in the ack; nothing stops at the first error.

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

-- id -> instance, for the current session.
local instances: { [string]: Instance } = {}
-- Root instance mounted under ServerStorage when serving a model project.
local mountedRoot: Instance? = nil
-- One fresh instance per class, to read default values for `reset`.
local defaults: { [string]: Instance | false } = {}

local function pathOf(instance: Instance): string
	return instance:GetFullName()
end

local serviceCache: { [string]: boolean } = {}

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

local function setProperty(instance: Instance, name: string, value: any, errors: { string })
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
		table.insert(errors, `{pathOf(instance)}: cannot set {name}: {err}`)
	end
end

local function setProperties(
	instance: Instance,
	properties: { [string]: any },
	errors: { string },
	pendingRefs: { PendingRef }
)
	for name, encoded in properties do
		if type(encoded) == "table" then
			local kind, v = next(encoded)
			if kind == nil then
				-- e.g. { "Ref": null } decoded from JSON as an empty table.
				setProperty(instance, name, nil, errors)
				continue
			elseif kind == "Ref" then
				if type(v) == "string" then
					table.insert(pendingRefs, { instance = instance, name = name, targetId = v })
				else
					setProperty(instance, name, nil, errors)
				end
				continue
			end
		end
		local ok, value = pcall(Wire.decode, encoded)
		if ok then
			setProperty(instance, name, value, errors)
		else
			table.insert(errors, `{pathOf(instance)}: cannot decode {name}: {value}`)
		end
	end
end

local function applyPendingRefs(pendingRefs: { PendingRef }, errors: { string })
	for _, entry in pendingRefs do
		local target = instances[entry.targetId]
		if target then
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
	local className = instance.ClassName
	if defaults[className] == nil then
		local ok, fresh = pcall(Instance.new, className)
		defaults[className] = if ok then fresh else false
	end
	local fresh = defaults[className]
	if not fresh then
		table.insert(errors, `{pathOf(instance)}: cannot reset {name} (no default for {className})`)
		return
	end
	if name == "Attributes" then
		setProperty(instance, name, {}, errors)
	elseif name == "Tags" then
		setProperty(instance, name, {}, errors)
	else
		setProperty(instance, name, (fresh :: any)[name], errors)
	end
end

local function forget(instance: Instance)
	for id, known in instances do
		if known == instance or known:IsDescendantOf(instance) then
			instances[id] = nil
		end
	end
end

local function create(
	node: Node,
	parent: Instance,
	errors: { string },
	pendingRefs: { PendingRef }
): Instance?
	local instance: Instance
	if parent == game and isService(node.className) then
		instance = game:GetService(node.className :: any)
	else
		local ok, result = pcall(Instance.new, node.className :: any)
		if not ok then
			table.insert(errors, `{pathOf(parent)}.{node.name}: cannot create a {node.className}: {result}`)
			return nil
		end
		instance = result
		instance.Name = node.name
	end
	instances[node.id] = instance
	setProperties(instance, node.properties, errors, pendingRefs)
	for _, child in node.children do
		create(child, instance, errors, pendingRefs)
	end
	if instance.Parent ~= parent then
		local ok, err = pcall(function()
			instance.Parent = parent
		end)
		if not ok then
			table.insert(errors, `{pathOf(parent)}.{node.name}: cannot parent: {err}`)
		end
	end
	return instance
end

local function hydrate(node: Node, instance: Instance, errors: { string }, pendingRefs: { PendingRef })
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
			hydrate(childNode, table.remove(bucket, 1) :: Instance, errors, pendingRefs)
		elseif instance == game and isService(childNode.className) then
			-- A service with another name than its class, or one that does not exist yet.
			hydrate(childNode, game:GetService(childNode.className :: any), errors, pendingRefs)
		else
			create(childNode, instance, errors, pendingRefs)
		end
	end
	if not node.ignoreUnknownInstances then
		for _, bucket in existing do
			for _, unknown in bucket do
				local ok, err = pcall(unknown.Destroy, unknown)
				if not ok then
					table.insert(errors, `{pathOf(unknown)}: cannot remove: {err}`)
				end
			end
		end
	end
end

-- The whole tree. Returns the errors.
function Apply.sync(root: Node, mount: Mount?): { string }
	local errors: { string } = {}
	local pendingRefs: { PendingRef } = {}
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
		mountedRoot = create(root, serverStorage, errors, pendingRefs)
	else
		hydrate(root, game, errors, pendingRefs)
	end
	applyPendingRefs(pendingRefs, errors)
	return errors
end

-- One patch. Returns the errors.
function Apply.patch(message: any): { string }
	local errors: { string } = {}
	local pendingRefs: { PendingRef } = {}
	for _, id in message.removed do
		local instance = instances[id]
		if instance then
			forget(instance)
			local ok, err = pcall(instance.Destroy, instance)
			if not ok then
				table.insert(errors, `{pathOf(instance)}: cannot remove: {err}`)
			end
		end
	end
	for _, addition in message.added do
		local parent = instances[addition.parentId]
		if parent then
			create(addition.node, parent, errors, pendingRefs)
		else
			table.insert(errors, `cannot add {addition.node.name}: unknown parent {addition.parentId}`)
		end
	end
	for _, update in message.updated do
		local instance = instances[update.id]
		if instance then
			setProperties(instance, update.changed, errors, pendingRefs)
			for _, name in update.reset do
				resetProperty(instance, name, errors)
			end
		else
			table.insert(errors, `cannot update {update.id}: unknown instance`)
		end
	end
	applyPendingRefs(pendingRefs, errors)
	return errors
end

function Apply.count(): number
	local n = 0
	for _ in instances do
		n += 1
	end
	return n
end

return Apply
