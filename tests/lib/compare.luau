--!strict
-- Structural comparison of two place or model files: class, name, children (in order), every property the
-- reflection database knows for the class (read with pcall: both sides must agree on readability), attributes
-- and tags. Used to explain a byte difference against Rojo.

local roblox = require("@lune/roblox")

local db = roblox.getReflectionDatabase()

local compare = {}

local propertyCache: { [string]: { string } } = {}

local function propertiesOf(className: string): { string }
	local cached = propertyCache[className]
	if cached then
		return cached
	end
	local names: { string } = {}
	local current: string? = className
	while current do
		local class = db:GetClass(current)
		if not class then
			break
		end
		for name in class.Properties do
			if name ~= "Parent" and name ~= "Archivable" then
				table.insert(names, name)
			end
		end
		current = class.Superclass
	end
	table.sort(names)
	propertyCache[className] = names
	return names
end

local function show(value: any): string
	if type(value) == "string" then
		return if #value > 60
			then string.format("%q...(%d bytes)", string.sub(value, 1, 60), #value)
			else string.format("%q", value)
	end
	return tostring(value)
end

local function sameValue(a: any, b: any): boolean
	if typeof(a) ~= typeof(b) then
		return false
	elseif type(a) == "number" and a ~= a and b ~= b then
		return true
	end
	return a == b or tostring(a) == tostring(b)
end

local function compareMaps(a: { [string]: any }, b: { [string]: any }, where: string, diffs: { string })
	for key, value in a do
		if not sameValue(value, b[key]) then
			table.insert(diffs, `{where}[{key}]: {show(value)} ~= {show(b[key])}`)
		end
	end
	for key, value in b do
		if a[key] == nil then
			table.insert(diffs, `{where}[{key}]: missing ~= {show(value)}`)
		end
	end
end

local function compareInstance(
	a: roblox.Instance,
	b: roblox.Instance,
	where: string,
	diffs: { string }
): number
	if a.ClassName ~= b.ClassName then
		table.insert(diffs, `{where}: class {a.ClassName} ~= {b.ClassName}`)
		return 1
	end
	for _, name in propertiesOf(a.ClassName) do
		local okA, valueA = pcall(function()
			return (a :: any)[name]
		end)
		local okB, valueB = pcall(function()
			return (b :: any)[name]
		end)
		if okA ~= okB then
			table.insert(
				diffs,
				`{where}.{name}: {if okA then show(valueA) else "unreadable"} ~= {if okB
					then show(valueB)
					else "unreadable"}`
			)
		elseif okA and not sameValue(valueA, valueB) then
			table.insert(diffs, `{where}.{name}: {show(valueA)} ~= {show(valueB)}`)
		end
	end
	compareMaps(a:GetAttributes(), b:GetAttributes(), `{where}@attributes`, diffs)
	local tagsA = a:GetTags()
	local tagsB = b:GetTags()
	if table.concat(tagsA, ",") ~= table.concat(tagsB, ",") then
		table.insert(diffs, `{where}@tags: {table.concat(tagsA, ",")} ~= {table.concat(tagsB, ",")}`)
	end

	local childrenA = a:GetChildren()
	local childrenB = b:GetChildren()
	local count = 1
	for i = 1, math.max(#childrenA, #childrenB) do
		local childA = childrenA[i]
		local childB = childrenB[i]
		if not childA or not childB then
			local present = childA or childB :: roblox.Instance
			table.insert(diffs, `{where}: child {i} ({present.Name}) only in {if childA then "A" else "B"}`)
		elseif childA.Name ~= childB.Name then
			table.insert(diffs, `{where}: child {i} is {childA.Name} ~= {childB.Name}`)
		else
			count += compareInstance(childA, childB, `{where}.{childA.Name}`, diffs)
		end
	end
	return count
end

local function isPlace(filePath: string): boolean
	return string.match(string.lower(filePath), "%.rbxlx?$") ~= nil
end

-- Returns the differences (empty when equal) and the number of instances compared.
function compare.files(contentsA: string, contentsB: string, filePath: string): ({ string }, number)
	local diffs: { string } = {}
	if isPlace(filePath) then
		local a = roblox.deserializePlace(contentsA)
		local b = roblox.deserializePlace(contentsB)
		return diffs, compareInstance(a, b, "game", diffs)
	end
	local rootsA = roblox.deserializeModel(contentsA)
	local rootsB = roblox.deserializeModel(contentsB)
	if #rootsA ~= #rootsB then
		table.insert(diffs, `model roots: {#rootsA} ~= {#rootsB}`)
		return diffs, 0
	end
	local count = 0
	for i, root in rootsA do
		count += compareInstance(root, rootsB[i], root.Name, diffs)
	end
	return diffs, count
end

return compare
