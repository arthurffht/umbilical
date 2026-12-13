--!strict
-- Handles server-to-plugin RPC actions (`tree`, `eval`, `playtest`) in Edit mode (docs/reference/protocol.md).

local CollectionService = game:GetService("CollectionService")
local StudioTestService = game:GetService("StudioTestService")

local Utf8 = require(script.Parent.Utf8)

local Bridge = {}

local MAX_SOURCE_SNIPPET = 400
local MAX_SOURCE_FULL = 50000
local MAX_SERIALIZE_DEPTH = 6
local MAX_SERIALIZE_ITEMS = 200

local runningPlaytest = false

-- Converts arbitrary Luau/Roblox values into JSON-safe plain tables/primitives.
local function serialize(value: any, depth: number?, seen: { [any]: boolean }?): any
	local d = depth or 0
	local kind = typeof(value)
	if kind == "nil" or kind == "boolean" then
		return value
	elseif kind == "string" then
		return Utf8.sanitize(value)
	elseif kind == "number" then
		if value ~= value then
			return "NaN"
		elseif value == math.huge then
			return "Inf"
		elseif value == -math.huge then
			return "-Inf"
		end
		return value
	elseif kind == "Instance" then
		return Utf8.sanitize(value:GetFullName())
	elseif kind == "EnumItem" then
		return tostring(value)
	elseif kind == "Vector2" then
		return { x = value.X, y = value.Y }
	elseif kind == "Vector3" then
		return { x = value.X, y = value.Y, z = value.Z }
	elseif kind == "Color3" then
		return { r = value.R, g = value.G, b = value.B }
	elseif kind == "CFrame" then
		return { value:GetComponents() }
	elseif kind == "UDim" then
		return { scale = value.Scale, offset = value.Offset }
	elseif kind == "UDim2" then
		return {
			x = { scale = value.X.Scale, offset = value.X.Offset },
			y = { scale = value.Y.Scale, offset = value.Y.Offset },
		}
	elseif kind == "table" then
		if d >= MAX_SERIALIZE_DEPTH then
			return "[max depth]"
		end
		local visited: { [any]: boolean } = seen or {}
		if visited[value] then
			return "[cycle]"
		end
		visited[value] = true

		-- Detect dense array vs dictionary so JSON encodes cleanly.
		local count = 0
		local isArray = true
		for k in value do
			count += 1
			if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then
				isArray = false
			end
		end
		if isArray and count ~= #value then
			isArray = false
		end

		local out: { [any]: any } = {}
		local written = 0
		if isArray then
			for i = 1, math.min(#value, MAX_SERIALIZE_ITEMS) do
				out[i] = serialize(value[i], d + 1, visited)
			end
		else
			for k, v in value do
				written += 1
				if written > MAX_SERIALIZE_ITEMS then
					out["..."] = `{count - MAX_SERIALIZE_ITEMS} more keys`
					break
				end
				out[Utf8.sanitize(tostring(k))] = serialize(v, d + 1, visited)
			end
		end
		visited[value] = nil
		return out
	end
	return Utf8.sanitize(tostring(value))
end

local function resolvePath(pathText: string?): (Instance?, string?)
	if not pathText or pathText == "" or pathText == "game" or pathText == "DataModel" then
		return game, nil
	end
	local segments: { string } = {}
	for part in string.gmatch(pathText, "[^./\\]+") do
		table.insert(segments, part)
	end
	if #segments > 0 and (segments[1] == "game" or segments[1] == "DataModel") then
		table.remove(segments, 1)
	end
	local current: Instance = game
	for i, segment in segments do
		local nextInst: Instance? = current:FindFirstChild(segment)
		if not nextInst and i == 1 then
			local okService, svc = pcall(function()
				return game:FindService(segment)
			end)
			if okService and svc then
				nextInst = svc
			end
		end
		if not nextInst then
			return nil,
				`instance not found at '{pathText}' (missing '{segment}' under {current:GetFullName()})`
		end
		current = nextInst
	end
	return current, nil
end

local INSPECT_PROPS = {
	"Enabled",
	"Disabled",
	"RunContext",
	"Value",
	"Text",
	"Anchored",
	"CanCollide",
	"Transparency",
	"Size",
	"Position",
	"Color",
	"Material",
	"Archivable",
	"Gravity",
}

local function inspectProperties(instance: Instance, fullSource: boolean): { [string]: any }
	local props: { [string]: any } = {}
	for _, name in INSPECT_PROPS do
		local ok, val = pcall(function()
			return (instance :: any)[name]
		end)
		if ok and val ~= nil then
			props[name] = serialize(val, 0)
		end
	end
	if instance:IsA("LuaSourceContainer") then
		local ok, src = pcall(function()
			return (instance :: any).Source
		end)
		if ok and type(src) == "string" then
			props.SourceLength = #src
			local _, lines = string.gsub(src, "\n", "\n")
			props.SourceLines = lines + 1
			local cap = if fullSource then MAX_SOURCE_FULL else MAX_SOURCE_SNIPPET
			props.Source = if #src > cap then string.sub(src, 1, cap) .. "\n... (truncated)" else src
		end
	end
	return props
end

local function handleTree(params: { [string]: any }): any
	local root, err = resolvePath(if type(params.path) == "string" then params.path else nil)
	if not root then
		error(err or "instance not found", 0)
	end
	local maxDepth = math.clamp(tonumber(params.depth) or 3, 0, 10)
	local maxNodes = math.clamp(tonumber(params.maxNodes) or 200, 1, 1000)
	local includeProps = params.includeProperties == true
	local visited = 0
	local truncated = false

	local function walk(instance: Instance, depth: number): { [string]: any }
		visited += 1
		local rawChildren = instance:GetChildren()
		local node: { [string]: any } = {
			name = instance.Name,
			className = instance.ClassName,
			path = instance:GetFullName(),
			childCount = #rawChildren,
		}
		if includeProps or (depth == 0 and maxDepth == 0) then
			local attrs = instance:GetAttributes()
			if next(attrs) ~= nil then
				node.attributes = serialize(attrs, 0)
			end
			local tags = CollectionService:GetTags(instance)
			if #tags > 0 then
				node.tags = tags
			end
			node.properties = inspectProperties(instance, depth == 0 and maxDepth == 0)
		end
		if depth < maxDepth and #rawChildren > 0 then
			local children: { any } = {}
			for _, child in rawChildren do
				if visited >= maxNodes then
					truncated = true
					break
				end
				table.insert(children, walk(child, depth + 1))
			end
			node.children = children
		elseif #rawChildren > 0 then
			node.hasMoreChildren = true
		end
		return node
	end

	local tree = walk(root, 0)
	return {
		root = tree,
		nodeCount = visited,
		truncated = truncated,
	}
end

local function formatArgs(...: any): string
	local n = select("#", ...)
	local parts: { string } = table.create(n)
	for i = 1, n do
		parts[i] = Utf8.sanitize(tostring(select(i, ...)))
	end
	return table.concat(parts, "\t")
end

local function handleEval(params: { [string]: any }): any
	local code = params.code
	if type(code) ~= "string" then
		error("eval requires a string 'code' parameter", 0)
	end

	local started = os.clock()
	local output: { { level: string, message: string } } = {}

	local function capturePrint(...: any)
		local line = formatArgs(...)
		table.insert(output, { level = "output", message = line })
		print(...)
	end
	local function captureWarn(...: any)
		local line = formatArgs(...)
		table.insert(output, { level = "warning", message = line })
		warn(...)
	end

	-- Compile inside a disposable ModuleScript so full Luau syntax works without LoadStringEnabled.
	local runner = Instance.new("ModuleScript")
	runner.Name = "UmbilicalEval"
	runner.Archivable = false
	runner.Source = "return function(print, warn)\n" .. code .. "\nend\n"

	local okCompile, compiled = pcall(require :: any, runner)
	runner:Destroy()
	if not okCompile then
		error(`compile error: {tostring(compiled)}`, 0)
	end
	if type(compiled) ~= "function" then
		error("eval wrapper did not return a function", 0)
	end

	local packed = table.pack(pcall(compiled, capturePrint, captureWarn))
	local okRun = packed[1] == true
	local elapsed = os.clock() - started
	if not okRun then
		error(tostring(packed[2]), 0)
	end

	local valueCount = packed.n - 1
	local serializedValue: any = nil
	local serializedValues: { any }? = nil
	if valueCount == 1 then
		serializedValue = serialize(packed[2], 0)
	elseif valueCount > 1 then
		serializedValue = serialize(packed[2], 0)
		local list: { any } = {}
		for i = 2, packed.n do
			list[i - 1] = serialize(packed[i], 0)
		end
		serializedValues = list
	end

	return {
		value = serializedValue,
		values = serializedValues,
		output = output,
		seconds = elapsed,
	}
end

local function handlePlaytest(params: { [string]: any }): any
	if runningPlaytest then
		error("a playtest is already running in Studio", 0)
	end
	runningPlaytest = true
	local args = params.args
	local maxRetries = math.clamp(tonumber(params.retries) or 3, 1, 5)
	local startedTotal = os.clock()

	local ok, result = pcall(function()
		local lastOk = false
		local lastResult: any = nil
		for attempt = 1, maxRetries do
			local startedAttempt = os.clock()
			lastOk, lastResult = pcall(function()
				return StudioTestService:ExecutePlayModeAsync(args)
			end)
			-- Studio can return nil immediately while settling right after place load: retry briefly.
			if
				not (
					lastOk
					and lastResult == nil
					and os.clock() - startedAttempt < 5
					and attempt < maxRetries
				)
			then
				break
			end
			task.wait(2)
		end
		if not lastOk then
			error(tostring(lastResult), 0)
		end
		return lastResult
	end)

	runningPlaytest = false
	if not ok then
		error(tostring(result), 0)
	end
	return {
		value = serialize(result, 0),
		seconds = os.clock() - startedTotal,
	}
end

function Bridge.handle(action: string, params: { [string]: any }): (boolean, any, string?)
	local ok, result = pcall(function(): any
		if action == "tree" then
			return handleTree(params)
		elseif action == "eval" then
			return handleEval(params)
		elseif action == "playtest" then
			return handlePlaytest(params)
		end
		error(`unknown RPC action '{action}'`, 0)
	end)
	if ok then
		return true, result, nil
	end
	return false, nil, tostring(result)
end

return Bridge
