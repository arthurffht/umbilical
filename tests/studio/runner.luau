--!strict
-- Runs inside Studio (official CLI, RunScript task, command bar permissions) for tests/studio.luau. For each step
-- the harness serves, it waits until the Umbilical plugin has acknowledged the expected revision on the umbilical
-- server, then reports what the open place really holds for the expected tree: classes, the listed properties
-- (encoded as on the wire) and unexpected children. The harness compares that with the files.

local HttpService = game:GetService("HttpService")

local HARNESS = "http://127.0.0.1:__HARNESS_PORT__"
local SERVER = "http://127.0.0.1:__SERVER_PORT__"
local MARK = "[UMBILICAL-TEST]"

pcall(function()
	HttpService.HttpEnabled = true
end)

local function emit(text: string)
	print(MARK .. " " .. text)
end

local function get(url: string): any
	local ok, body = pcall(HttpService.GetAsync, HttpService, url, true)
	if not ok then
		return nil
	end
	local decoded, value = pcall(HttpService.JSONDecode, HttpService, body)
	return if decoded then value else nil
end

local function post(url: string, value: any)
	pcall(
		HttpService.PostAsync,
		HttpService,
		url,
		HttpService:JSONEncode(value),
		Enum.HttpContentType.ApplicationJson
	)
end

local function enumParts(item: EnumItem): { string }
	return { tostring(item.EnumType), item.Name }
end

local function encode(value: any, name: string): any
	if name == "Attributes" then
		local out = {}
		for key, attribute in value do
			out[key] = encode(attribute, "")
		end
		return { Attributes = out }
	elseif name == "Tags" then
		return { Tags = value }
	end
	local kind = typeof(value)
	if kind == "string" then
		return { String = value }
	elseif kind == "boolean" then
		return { Bool = value }
	elseif kind == "number" then
		return { Number = value }
	elseif kind == "EnumItem" then
		return { Enum = enumParts(value) }
	elseif kind == "Vector2" or kind == "Vector2int16" then
		return { [kind] = { value.X, value.Y } }
	elseif kind == "Vector3" or kind == "Vector3int16" then
		return { [kind] = { value.X, value.Y, value.Z } }
	elseif kind == "Color3" then
		return { Color3 = { value.R, value.G, value.B } }
	elseif kind == "CFrame" then
		return { CFrame = { value:GetComponents() } }
	elseif kind == "UDim" then
		return { UDim = { value.Scale, value.Offset } }
	elseif kind == "UDim2" then
		return { UDim2 = { value.X.Scale, value.X.Offset, value.Y.Scale, value.Y.Offset } }
	elseif kind == "NumberRange" then
		return { NumberRange = { value.Min, value.Max } }
	elseif kind == "Rect" then
		return { Rect = { value.Min.X, value.Min.Y, value.Max.X, value.Max.Y } }
	elseif kind == "BrickColor" then
		return { BrickColor = value.Number }
	elseif kind == "NumberSequence" then
		local out = {}
		for _, k in value.Keypoints do
			table.insert(out, { k.Time, k.Value, k.Envelope })
		end
		return { NumberSequence = out }
	elseif kind == "ColorSequence" then
		local out = {}
		for _, k in value.Keypoints do
			table.insert(out, { k.Time, k.Value.R, k.Value.G, k.Value.B })
		end
		return { ColorSequence = out }
	elseif kind == "Font" then
		return { Font = { value.Family, value.Weight.Name, value.Style.Name } }
	elseif kind == "PhysicalProperties" then
		return {
			PhysicalProperties = {
				value.Density,
				value.Friction,
				value.Elasticity,
				value.FrictionWeight,
				value.ElasticityWeight,
			},
		}
	elseif kind == "Content" then
		return { Content = value.Uri or "" }
	elseif kind == "Instance" then
		return { Ref = (value :: Instance):GetFullName() }
	elseif kind == "nil" then
		return { Nil = true }
	end
	return { Unknown = kind }
end

local function read(instance: Instance, name: string): any
	if name == "Attributes" then
		return encode(instance:GetAttributes(), name)
	elseif name == "Tags" then
		return encode(instance:GetTags(), name)
	end
	local ok, value = pcall(function()
		return (instance :: any)[name]
	end)
	return if ok then encode(value, name) else { Unreadable = tostring(value) }
end

-- `expected`: { name, className, properties = { names }, strict, children }.
local function report(instance: Instance, expected: any): any
	local out =
		{ name = instance.Name, className = instance.ClassName, properties = {}, children = {}, extra = {} }
	for _, name in expected.properties do
		out.properties[name] = read(instance, name)
	end
	local claimed: { [Instance]: boolean } = {}
	for _, child in expected.children do
		local found: Instance? = nil
		for _, candidate in instance:GetChildren() do
			if
				not claimed[candidate]
				and candidate.Name == child.name
				and candidate.ClassName == child.className
			then
				found = candidate
				break
			end
		end
		if found then
			claimed[found] = true
			table.insert(out.children, report(found, child))
		else
			table.insert(out.children, { name = child.name, className = child.className, missing = true })
		end
	end
	for _, candidate in instance:GetChildren() do
		if not claimed[candidate] then
			table.insert(out.extra, candidate.Name)
		end
	end
	return out
end

local function acked(revision: number): boolean
	local status = get(SERVER .. "/status")
	if not status then
		return false
	end
	for _, client in status.clients do
		if (client.ackedRevision or 0) >= revision then
			return true
		end
	end
	return false
end

emit("started")
local started = os.clock()
local lastStep = -1
while os.clock() - started < 600 do
	local step = get(HARNESS .. "/step")
	if step == nil then
		task.wait(0.2)
		continue
	end
	if step.done then
		break
	end
	if step.ready and step.step ~= lastStep then
		lastStep = step.step
		local waited = os.clock()
		while not acked(step.revision) and os.clock() - waited < 20 do
			task.wait(0.1)
		end
		local ok = acked(step.revision)
		local targetRoot: Instance? = game
		if step.mount == "ServerStorage" then
			local serverStorage = game:GetService("ServerStorage")
			local found: Instance? = nil
			for _, child in serverStorage:GetChildren() do
				if child.Name == step.expected.name and child.ClassName == step.expected.className then
					found = child
					break
				end
			end
			targetRoot = found
		end
		local treeReport = if targetRoot
			then report(targetRoot, step.expected)
			else { name = step.expected.name, className = step.expected.className, missing = true }
		post(HARNESS .. "/report", {
			step = step.step,
			acked = ok,
			seconds = os.clock() - waited,
			tree = treeReport,
		})
	end
	task.wait(0.1)
end
emit("done")
