--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")

type SourcemapNode = {
	name: string,
	className: string,
	filePaths: { string }?,
	children: { SourcemapNode }?,
}

local function normalizeFilePaths(paths: { string }?): { string }
	local out: { string } = {}
	if paths then
		for _, p in paths do
			local norm = string.gsub(p, "\\", "/")
			table.insert(out, norm)
		end
		table.sort(out)
	end
	return out
end

local function compareFilePaths(a: { string }?, b: { string }?, path: string, diffs: { string })
	local listA = normalizeFilePaths(a)
	local listB = normalizeFilePaths(b)
	if #listA ~= #listB then
		table.insert(diffs, `{path}.filePaths count mismatch (A={#listA}, B={#listB})`)
		return
	end
	for i = 1, #listA do
		if listA[i] ~= listB[i] then
			table.insert(diffs, `{path}.filePaths[{i}]: {listA[i]} ~= {listB[i]}`)
		end
	end
end

local function indexChildren(children: { SourcemapNode }?): ({ string }, { [string]: SourcemapNode })
	local map: { [string]: SourcemapNode } = {}
	local names: { string } = {}
	if children then
		for _, child in children do
			if map[child.name] then
				error(`Duplicate child name '{child.name}' in sourcemap`)
			end
			map[child.name] = child
			table.insert(names, child.name)
		end
	end
	table.sort(names)
	return names, map
end

local function compareNodes(a: SourcemapNode, b: SourcemapNode, path: string, diffs: { string }): number
	local count = 1
	if a.name ~= b.name then
		table.insert(diffs, `{path}.name: {a.name} ~= {b.name}`)
	end
	if a.className ~= b.className then
		table.insert(diffs, `{path}.className: {a.className} ~= {b.className}`)
	end
	compareFilePaths(a.filePaths, b.filePaths, path, diffs)

	local namesA, mapA = indexChildren(a.children)
	local namesB, mapB = indexChildren(b.children)
	local seen: { [string]: boolean } = {}
	local allNames: { string } = {}
	for _, n in namesA do
		if not seen[n] then
			seen[n] = true
			table.insert(allNames, n)
		end
	end
	for _, n in namesB do
		if not seen[n] then
			seen[n] = true
			table.insert(allNames, n)
		end
	end
	table.sort(allNames)

	for _, childName in allNames do
		local cA = mapA[childName]
		local cB = mapB[childName]
		local childPath = `{path}.{childName}`
		if not cA then
			table.insert(diffs, `{childPath}: missing in A`)
		elseif not cB then
			table.insert(diffs, `{childPath}: missing in B`)
		else
			count += compareNodes(cA, cB, childPath, diffs)
		end
	end

	return count
end

if #process.args ~= 2 then
	print("Usage: lune run spike/build/compare-sourcemap.luau <a.json> <b.json>")
	process.exit(1)
end

local pathA = process.args[1]
local pathB = process.args[2]

if not fs.isFile(pathA) then
	print("File not found: " .. pathA)
	process.exit(1)
end
if not fs.isFile(pathB) then
	print("File not found: " .. pathB)
	process.exit(1)
end

local rootA = serde.decode("json", fs.readFile(pathA)) :: SourcemapNode
local rootB = serde.decode("json", fs.readFile(pathB)) :: SourcemapNode

local diffs: { string } = {}
local totalNodes = compareNodes(rootA, rootB, rootA.name or "root", diffs)

if #diffs > 0 then
	for _, line in diffs do
		print(line)
	end
	process.exit(1)
else
	print(`IDENTICAL {totalNodes} nodes`)
end
