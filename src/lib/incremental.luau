--!strict
-- Incremental snapshot state for `umbilical serve`: maps filesystem watcher events to the Snapshot nodes whose
-- relevantPaths they touch, re-snapshots only those subtrees (falling back to a full snapshot for project files,
-- optional $path creation, overflows, or root changes), and shallow-clones only the ancestor chain to `root`.

local pathLib = require("./path")
local projectLib = require("./project")
local snapshotLib = require("./snapshot")
local sourcemapLib = require("./sourcemap")
local vfsLib = require("./vfs")
local watcher = require("./watcher")

type Snapshot = snapshotLib.Snapshot

local MAX_SOURCE = 200000

local incremental = {}

export type State = {
	projectPath: string,
	root: Snapshot,
	project: projectLib.Project,
	origins: snapshotLib.OriginMap,
	parents: { [Snapshot]: Snapshot },
	pathToNodes: { [string]: { Snapshot } },
	alwaysRelevant: { [string]: boolean },
	relevant: { [string]: boolean },
	smCache: sourcemapLib.NodeCache,
	longSourceNodes: { [Snapshot]: string },
}

local function rootPrefix(root: Snapshot): string
	return if root.className == "DataModel" then "game" else "ServerStorage." .. root.name
end

local function addNodeToIndexes(
	node: Snapshot,
	parent: Snapshot?,
	prefix: string,
	parents: { [Snapshot]: Snapshot },
	pathToNodes: { [string]: { Snapshot } },
	relevant: { [string]: boolean },
	longSourceNodes: { [Snapshot]: string }
)
	if parent then
		parents[node] = parent
	end
	for _, p in node.relevantPaths do
		local lp = string.lower(p)
		local list = pathToNodes[lp]
		if not list then
			list = {}
			pathToNodes[lp] = list
		end
		table.insert(list, node)
		relevant[lp] = true
	end
	local source = node.properties.Source
	if type(source) == "string" and #source >= MAX_SOURCE then
		longSourceNodes[node] =
			`{prefix}: Source is {#source} characters; Studio refuses {MAX_SOURCE} or more, so it will not sync`
	end
	for _, child in node.children do
		addNodeToIndexes(
			child,
			node,
			`{prefix}.{child.name}`,
			parents,
			pathToNodes,
			relevant,
			longSourceNodes
		)
	end
end

local function removeSubtreeFromIndexes(state: State, node: Snapshot)
	state.parents[node] = nil
	state.origins.nodes[node] = nil
	state.longSourceNodes[node] = nil
	for _, p in node.relevantPaths do
		local lp = string.lower(p)
		local list = state.pathToNodes[lp]
		if list then
			local idx = table.find(list, node)
			if idx then
				table.remove(list, idx)
			end
			if #list == 0 then
				state.pathToNodes[lp] = nil
				if not state.alwaysRelevant[lp] then
					state.relevant[lp] = nil
				end
			end
		end
	end
	for _, child in node.children do
		removeSubtreeFromIndexes(state, child)
	end
end

local function swapAncestorInIndexes(state: State, oldNode: Snapshot, newNode: Snapshot, newParent: Snapshot?)
	state.parents[oldNode] = nil
	if newParent then
		state.parents[newNode] = newParent
	end
	local oldOrigin = state.origins.nodes[oldNode]
	if oldOrigin then
		state.origins.nodes[newNode] = oldOrigin
		state.origins.nodes[oldNode] = nil
	end
	local oldWarn = state.longSourceNodes[oldNode]
	if oldWarn then
		state.longSourceNodes[newNode] = oldWarn
		state.longSourceNodes[oldNode] = nil
	end
	for _, p in oldNode.relevantPaths do
		local lp = string.lower(p)
		local list = state.pathToNodes[lp]
		if list then
			local idx = table.find(list, oldNode)
			if idx then
				list[idx] = newNode
			end
		end
	end
	for _, child in newNode.children do
		state.parents[child] = newNode
	end
end

local function nodeWhere(state: State, node: Snapshot): string
	local parts: { string } = {}
	local cur: Snapshot? = node
	while cur do
		local p = state.parents[cur]
		if not p then
			table.insert(parts, 1, rootPrefix(cur))
			break
		end
		table.insert(parts, 1, cur.name)
		cur = p
	end
	return table.concat(parts, ".")
end

local function buildState(
	projectPath: string,
	root: Snapshot,
	project: projectLib.Project,
	origins: snapshotLib.OriginMap
): State
	local parents: { [Snapshot]: Snapshot } = {}
	local pathToNodes: { [string]: { Snapshot } } = {}
	local alwaysRelevant: { [string]: boolean } = {}
	local relevant: { [string]: boolean } = {}
	local longSourceNodes: { [Snapshot]: string } = {}

	for p in watcher.relevantSet(nil, project) do
		alwaysRelevant[p] = true
		relevant[p] = true
	end
	for p in origins.projectFiles do
		alwaysRelevant[p] = true
		relevant[p] = true
	end
	for p in origins.pendingOptionalPaths do
		alwaysRelevant[p] = true
		relevant[p] = true
	end

	addNodeToIndexes(root, nil, rootPrefix(root), parents, pathToNodes, relevant, longSourceNodes)

	return {
		projectPath = projectPath,
		root = root,
		project = project,
		origins = origins,
		parents = parents,
		pathToNodes = pathToNodes,
		alwaysRelevant = alwaysRelevant,
		relevant = relevant,
		smCache = sourcemapLib.newCache(),
		longSourceNodes = longSourceNodes,
	}
end

function incremental.init(projectPath: string): (State, vfsLib.Vfs)
	local files = vfsLib.new()
	local root, project, origins = snapshotLib.fromProject(projectPath, files, { trackOrigins = true })
	local state = buildState(projectPath, root, project, origins :: snapshotLib.OriginMap)
	return state, files
end

function incremental.warnings(state: State): { string }
	local out: { string } = {}
	for _, warning in state.longSourceNodes do
		table.insert(out, warning)
	end
	table.sort(out)
	return out
end

local function fullSnapshot(state: State): (boolean, Snapshot, projectLib.Project, vfsLib.Vfs, boolean)
	local files = vfsLib.new()
	local root, project, origins = snapshotLib.fromProject(state.projectPath, files, { trackOrigins = true })
	local nextState = buildState(state.projectPath, root, project, origins :: snapshotLib.OriginMap)
	state.root = nextState.root
	state.project = nextState.project
	state.origins = nextState.origins
	state.parents = nextState.parents
	state.pathToNodes = nextState.pathToNodes
	state.alwaysRelevant = nextState.alwaysRelevant
	state.relevant = nextState.relevant
	state.smCache = nextState.smCache
	state.longSourceNodes = nextState.longSourceNodes
	return true, root, project, files, true
end

local function touchesPendingOptional(pending: { [string]: boolean }, lowerPath: string): boolean
	if next(pending) == nil then
		return false
	end
	local cur = lowerPath
	while true do
		if pending[cur] then
			return true
		end
		local parent = pathLib.parent(cur)
		if parent == cur or parent == "." or #parent < 3 then
			break
		end
		cur = parent
	end
	return false
end

-- Whether one of `node`'s paths is `lowerPath` with the file name spelled exactly `name`. Paths are keyed in lower
-- case; on a case-sensitive file system `Shared` and `shared` are two entries with one key (rojo#640).
local function spelledAs(node: Snapshot, lowerPath: string, name: string): boolean
	for _, p in node.relevantPaths do
		if string.lower(p) == lowerPath and pathLib.fileName(p) == name then
			return true
		end
	end
	return false
end

-- Applies a batch of watcher events incrementally. Returns (changed, newRoot, project, vfs, didFullFallback).
-- Any error raised while re-snapshotting leaves `state` unmutated.
function incremental.applyEvents(
	state: State,
	events: { watcher.Event },
	forceFull: boolean?
): (boolean, Snapshot, projectLib.Project, vfsLib.Vfs, boolean)
	if #events == 0 then
		return false, state.root, state.project, vfsLib.new(), false
	end
	if forceFull then
		return fullSnapshot(state)
	end

	local dirtySet: { [Snapshot]: boolean } = {}
	for _, event in events do
		if event.kind == "Overflow" then
			return fullSnapshot(state)
		end
		local lower = string.lower(event.path)
		if projectLib.isProjectFile(lower) or state.origins.projectFiles[lower] then
			return fullSnapshot(state)
		end
		if touchesPendingOptional(state.origins.pendingOptionalPaths, lower) then
			return fullSnapshot(state)
		end

		local directHits = state.pathToNodes[lower]
		if directHits then
			local eventName = pathLib.fileName(event.path)
			for _, node in directHits do
				if not state.origins.nodes[node] or node == state.root then
					return fullSnapshot(state)
				end
				dirtySet[node] = true
				-- An entry spelled differently from the node's (a case-only rename): the node alone would be
				-- re-read under its old name, so the parent re-reads its folder.
				if event.kind ~= "Changed" and not spelledAs(node, lower, eventName) then
					local parent = state.parents[node]
					if not parent or parent == state.root or not state.origins.nodes[parent] then
						return fullSnapshot(state)
					end
					dirtySet[parent] = true
				end
			end
		else
			local cur = pathLib.parent(lower)
			while cur ~= "." and cur ~= "/" and #cur >= 3 do
				local ancHits = state.pathToNodes[cur]
				if ancHits then
					for _, anc in ancHits do
						local orig = state.origins.nodes[anc]
						if not orig or anc == state.root then
							return fullSnapshot(state)
						end
						if
							#orig.context.ignoreRules == 0
							or not snapshotLib.isIgnored(orig.context, event.path)
						then
							dirtySet[anc] = true
						end
					end
					break
				end
				local nextCur = pathLib.parent(cur)
				if nextCur == cur then
					break
				end
				cur = nextCur
			end
		end
	end

	if next(dirtySet) == nil then
		return false, state.root, state.project, vfsLib.new(), false
	end

	-- Deduplicate dirty nodes: if an ancestor is also dirty, skip the descendant.
	local deduped: { Snapshot } = {}
	for node in dirtySet do
		local subsumed = false
		local p = state.parents[node]
		while p do
			if dirtySet[p] then
				subsumed = true
				break
			end
			p = state.parents[p]
		end
		if not subsumed then
			table.insert(deduped, node)
		end
	end

	local snapFiles = vfsLib.new()
	local newOrigins: snapshotLib.OriginMap = {
		nodes = {},
		projectFiles = {},
		pendingOptionalPaths = {},
	}
	local replacements: { [Snapshot]: Snapshot | false } = {}
	local contextCache: { [any]: snapshotLib.Context } = {}

	local function clonedContext(origCtx: snapshotLib.Context): snapshotLib.Context
		local cached = contextCache[origCtx]
		if cached then
			return cached
		end
		local copy: snapshotLib.Context = {
			ignoreRules = origCtx.ignoreRules,
			syncRules = origCtx.syncRules,
			emitLegacyScripts = origCtx.emitLegacyScripts,
			vfs = snapFiles,
			origins = newOrigins,
		}
		contextCache[origCtx] = copy
		return copy
	end

	for _, dirtyNode in deduped do
		local orig = state.origins.nodes[dirtyNode]
		local ctx = clonedContext(orig.context)
		local newSub: Snapshot?
		if orig.kind == "projectNode" then
			newSub = snapshotLib.snapshotNodeWithContext(
				ctx,
				orig.project :: projectLib.Project,
				orig.nodeName :: string,
				orig.projectNode :: projectLib.ProjectNode,
				orig.parentClass
			)
		elseif orig.kind == "dir" then
			newSub = snapshotLib.snapshotPathWithContext(ctx, orig.folder :: string)
		else
			newSub = snapshotLib.snapshotPathWithContext(ctx, orig.filePath :: string)
		end
		replacements[dirtyNode] = if newSub then newSub else false
	end

	-- Shallow-clone only the ancestors from each dirty node up to root.
	local clonedAncestors: { [Snapshot]: Snapshot } = {}
	local clonedOrder: { { old: Snapshot, copy: Snapshot, oldParent: Snapshot? } } = {}
	local dirtyParents: { [Snapshot]: Snapshot } = {}

	local function ensureClonedAncestor(node: Snapshot): Snapshot
		local existing = clonedAncestors[node]
		if existing then
			return existing
		end
		local copy = table.clone(node)
		copy.children = table.clone(node.children)
		clonedAncestors[node] = copy
		local parent = state.parents[node]
		if parent then
			local parentCopy = ensureClonedAncestor(parent)
			local idx = table.find(parentCopy.children, node)
			if idx then
				parentCopy.children[idx] = copy
			end
		end
		table.insert(clonedOrder, { old = node, copy = copy, oldParent = parent })
		return copy
	end

	for _, dirtyNode in deduped do
		local parent = state.parents[dirtyNode]
		if not parent then
			return fullSnapshot(state)
		end
		dirtyParents[dirtyNode] = parent
		local parentCopy = ensureClonedAncestor(parent)
		local idx = table.find(parentCopy.children, dirtyNode)
		if idx then
			local rep = replacements[dirtyNode]
			if rep == false then
				table.remove(parentCopy.children, idx)
			else
				parentCopy.children[idx] = rep :: Snapshot
			end
		end
	end

	-- Commit state updates now that all re-snapshots succeeded.
	local newRoot = clonedAncestors[state.root] or state.root

	for _, dirtyNode in deduped do
		removeSubtreeFromIndexes(state, dirtyNode)
	end

	for _, pair in clonedOrder do
		local newParent = if pair.oldParent then clonedAncestors[pair.oldParent] or pair.oldParent else nil
		swapAncestorInIndexes(state, pair.old, pair.copy, newParent)
	end

	for node, origin in newOrigins.nodes do
		state.origins.nodes[node] = origin
	end
	for pf in newOrigins.projectFiles do
		state.origins.projectFiles[pf] = true
		state.alwaysRelevant[pf] = true
		state.relevant[pf] = true
	end
	for opt in newOrigins.pendingOptionalPaths do
		state.origins.pendingOptionalPaths[opt] = true
		state.alwaysRelevant[opt] = true
		state.relevant[opt] = true
	end

	for _, dirtyNode in deduped do
		local rep = replacements[dirtyNode]
		if rep ~= false then
			local newSub = rep :: Snapshot
			local oldParent = dirtyParents[dirtyNode]
			local parentCopy = clonedAncestors[oldParent] or oldParent
			local prefix = if parentCopy
				then nodeWhere(state, parentCopy) .. "." .. newSub.name
				else rootPrefix(newSub)
			addNodeToIndexes(
				newSub,
				parentCopy,
				prefix,
				state.parents,
				state.pathToNodes,
				state.relevant,
				state.longSourceNodes
			)
		end
	end

	state.root = newRoot
	return true, newRoot, state.project, snapFiles, false
end

return incremental
