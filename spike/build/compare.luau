--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local WORKSPACE_PROPERTIES = {
	"AuthorityMode",
	"Gravity",
	"StreamingEnabled",
	"UseFixedSimulation",
	"NextGenerationReplication",
	"PlayerScriptsUseInputActionSystem",
}

local BASEPLATE_PROPERTIES = {
	"Anchored",
	"Locked",
	"Material",
	"Size",
	"Position",
}

local SPAWN_LOCATION_PROPERTIES = {
	"Anchored",
	"Size",
	"Position",
}

local function isPlaceFile(path: string): boolean
	local lower = string.lower(path)
	return string.sub(lower, -5) == ".rbxl" or string.sub(lower, -6) == ".rbxlx"
end

local function isModelFile(path: string): boolean
	local lower = string.lower(path)
	return string.sub(lower, -5) == ".rbxm" or string.sub(lower, -6) == ".rbxmx"
end

local function valuesEqual(a: any, b: any): boolean
	if typeof(a) ~= typeof(b) then
		return false
	end
	if type(a) == "number" and type(b) == "number" then
		if a ~= a and b ~= b then
			return true
		end
		return a == b
	end
	return a == b
end

local function formatValue(v: any): string
	if type(v) == "string" then
		return string.format("%q", v)
	end
	return tostring(v)
end

local function groupChildrenByName(parent: roblox.Instance): ({ string }, { [string]: { roblox.Instance } })
	local groups: { [string]: { roblox.Instance } } = {}
	local names: { string } = {}
	for _, child in parent:GetChildren() do
		local bucket = groups[child.Name]
		if not bucket then
			bucket = {}
			groups[child.Name] = bucket
			table.insert(names, child.Name)
		end
		table.insert(bucket, child)
	end
	table.sort(names)
	return names, groups
end

local function checkPropertyList(
	instA: roblox.Instance,
	instB: roblox.Instance,
	path: string,
	props: { string },
	diffs: { string }
)
	for _, propName in props do
		local okA, valA = pcall(function()
			return (instA :: any)[propName]
		end)
		local okB, valB = pcall(function()
			return (instB :: any)[propName]
		end)
		if okA ~= okB then
			table.insert(
				diffs,
				`{path}.{propName}: readable mismatch (A={if okA then formatValue(valA) else "missing"}, B={if okB
					then formatValue(valB)
					else "missing"})`
			)
		elseif okA and okB and not valuesEqual(valA, valB) then
			table.insert(diffs, `{path}.{propName}: {formatValue(valA)} ~= {formatValue(valB)}`)
		end
	end
end

local function compareInstances(
	instA: roblox.Instance,
	instB: roblox.Instance,
	path: string,
	diffs: { string }
): number
	local count = 1

	if instA.ClassName ~= instB.ClassName then
		table.insert(diffs, `{path}.ClassName: {instA.ClassName} ~= {instB.ClassName}`)
		return count
	end

	if instA:IsA("LuaSourceContainer") then
		local srcA = (instA :: any).Source
		local srcB = (instB :: any).Source
		if srcA ~= srcB then
			table.insert(diffs, `{path}.Source differs (len A={#srcA}, B={#srcB})`)
		end
		if instA.ClassName == "Script" then
			checkPropertyList(instA, instB, path, { "RunContext" }, diffs)
		end
	end

	if instA.ClassName == "Workspace" then
		checkPropertyList(instA, instB, path, WORKSPACE_PROPERTIES, diffs)
	elseif instA.Name == "Baseplate" or instA.ClassName == "Part" then
		checkPropertyList(instA, instB, path, BASEPLATE_PROPERTIES, diffs)
	elseif instA.ClassName == "SpawnLocation" then
		checkPropertyList(instA, instB, path, SPAWN_LOCATION_PROPERTIES, diffs)
	end

	local namesA, groupsA = groupChildrenByName(instA)
	local namesB, groupsB = groupChildrenByName(instB)

	local allNamesSet: { [string]: boolean } = {}
	local allNames: { string } = {}
	for _, n in namesA do
		if not allNamesSet[n] then
			allNamesSet[n] = true
			table.insert(allNames, n)
		end
	end
	for _, n in namesB do
		if not allNamesSet[n] then
			allNamesSet[n] = true
			table.insert(allNames, n)
		end
	end
	table.sort(allNames)

	for _, childName in allNames do
		local listA = groupsA[childName]
		local listB = groupsB[childName]
		local childPath = `{path}.{childName}`
		if not listA then
			table.insert(diffs, `{childPath}: missing in A (present in B x{#listB})`)
		elseif not listB then
			table.insert(diffs, `{childPath}: missing in B (present in A x{#listA})`)
		else
			if #listA ~= #listB then
				table.insert(diffs, `{childPath}: child count mismatch (A={#listA}, B={#listB})`)
			end
			local pairCount = math.min(#listA, #listB)
			for i = 1, pairCount do
				local suffixPath = if pairCount > 1 then `{childPath}[{i}]` else childPath
				count += compareInstances(listA[i], listB[i], suffixPath, diffs)
			end
		end
	end

	return count
end

if #process.args ~= 2 then
	print("Usage: lune run spike/build/compare.luau <a.rbxl|.rbxm> <b.rbxl|.rbxm>")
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

local placeA = isPlaceFile(pathA)
local placeB = isPlaceFile(pathB)
local modelA = isModelFile(pathA)
local modelB = isModelFile(pathB)

if (not placeA and not modelA) or (not placeB and not modelB) then
	print("Unsupported file extension (expected .rbxl/.rbxlx or .rbxm/.rbxmx)")
	process.exit(1)
end
if placeA ~= placeB then
	print("Cannot compare a place file with a model file")
	process.exit(1)
end

local diffs: { string } = {}
local totalInstances = 0

if placeA then
	local dmA = roblox.deserializePlace(fs.readFile(pathA))
	local dmB = roblox.deserializePlace(fs.readFile(pathB))
	totalInstances = compareInstances(dmA, dmB, "DataModel", diffs)
else
	local rootsA = roblox.deserializeModel(fs.readFile(pathA))
	local rootsB = roblox.deserializeModel(fs.readFile(pathB))
	if #rootsA ~= #rootsB then
		table.insert(diffs, `Model root count mismatch (A={#rootsA}, B={#rootsB})`)
	end
	local byNameA: { [string]: roblox.Instance } = {}
	local byNameB: { [string]: roblox.Instance } = {}
	local rootNames: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, r in rootsA do
		byNameA[r.Name] = r
		if not seen[r.Name] then
			seen[r.Name] = true
			table.insert(rootNames, r.Name)
		end
	end
	for _, r in rootsB do
		byNameB[r.Name] = r
		if not seen[r.Name] then
			seen[r.Name] = true
			table.insert(rootNames, r.Name)
		end
	end
	table.sort(rootNames)
	for _, name in rootNames do
		local rA = byNameA[name]
		local rB = byNameB[name]
		if not rA then
			table.insert(diffs, `{name}: missing in A`)
		elseif not rB then
			table.insert(diffs, `{name}: missing in B`)
		else
			totalInstances += compareInstances(rA, rB, name, diffs)
		end
	end
end

if #diffs > 0 then
	for _, line in diffs do
		print(line)
	end
	process.exit(1)
else
	print(`IDENTICAL {totalInstances} instances`)
end
