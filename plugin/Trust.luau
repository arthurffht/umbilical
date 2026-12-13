--!strict
-- Remembered sync for published places (docs/engineering/pairing.md): what is stored on this device for a place, the decision to
-- start a sync without asking, and the fingerprint of a place's content. No Studio API here, so the Lune unit tests
-- can run it; `digest` takes anything with GetDescendants, GetFullName, ClassName, IsA and Source.

local Trust = {}

-- Plugin setting holding every binding, keyed by `GameId:PlaceId`. Stored on this device only.
Trust.SETTING = "TrustedPlaces"

export type Binding = {
	projectId: string,
	project: string,
	savedAt: number,
	roots: { string },
	-- The fingerprint of the place as a session opened, before its first sync.
	openDigest: string?,
	-- The fingerprint after the last acknowledged sync.
	lastDigest: string?,
}

function Trust.key(gameId: number, placeId: number): string
	return `{gameId}:{placeId}`
end

-- Reads a binding out of the stored settings table, ignoring anything malformed.
function Trust.binding(stored: any, key: string): Binding?
	if type(stored) ~= "table" then
		return nil
	end
	local raw = stored[key]
	if type(raw) ~= "table" or type(raw.projectId) ~= "string" or type(raw.project) ~= "string" then
		return nil
	end
	local roots: { string } = {}
	if type(raw.roots) == "table" then
		for _, name in raw.roots do
			if type(name) == "string" then
				table.insert(roots, name)
			end
		end
	end
	return {
		projectId = raw.projectId,
		project = raw.project,
		savedAt = if type(raw.savedAt) == "number" then raw.savedAt else 0,
		roots = roots,
		openDigest = if type(raw.openDigest) == "string" then raw.openDigest else nil,
		lastDigest = if type(raw.lastDigest) == "string" then raw.lastDigest else nil,
	}
end

-- A copy of the stored table with `key` set to `binding` (or removed when nil).
function Trust.with(stored: any, key: string, binding: Binding?): { [string]: any }
	local out: { [string]: any } = if type(stored) == "table" then table.clone(stored) else {}
	out[key] = binding
	return out
end

-- Whether to send `start` without asking. When not, the reason to show (nil when nothing was remembered).
function Trust.decide(binding: Binding?, projectId: string?, digestNow: string?): (boolean, string?)
	if not binding then
		return false, nil
	end
	if type(projectId) ~= "string" or projectId ~= binding.projectId then
		return false, "Another project or checkout is serving this port."
	end
	if not digestNow or (binding.openDigest == nil and binding.lastDigest == nil) then
		return false, "No record of the last sync."
	end
	if digestNow == binding.openDigest or digestNow == binding.lastDigest then
		return true, nil
	end
	return false, "This place changed since the last sync."
end

-- 32-bit FNV-1a over 4-byte words, then the remaining bytes. The prime is 2^24 + 403: shifting and adding keeps every
-- step exact in a double.
local function mix(h: number, value: number): number
	h = bit32.bxor(h, value)
	return (bit32.lshift(h, 24) + h * 403) % 4294967296
end

function Trust.hash(text: string, seed: number?): number
	local h = seed or 2166136261
	local data = buffer.fromstring(text)
	local size = buffer.len(data)
	local words = size // 4
	for i = 0, words - 1 do
		h = mix(h, buffer.readu32(data, i * 4))
	end
	for i = words * 4, size - 1 do
		h = mix(h, buffer.readu8(data, i))
	end
	return h
end

-- The fingerprint of everything under `roots`: each descendant's full name and class, and each script's source.
-- Sorted, so it does not depend on child order.
function Trust.digest(roots: { any }): string
	local entries: { string } = {}
	for _, root in roots do
		for _, inst in root:GetDescendants() do
			local line = inst:GetFullName() .. "\0" .. inst.ClassName
			if inst:IsA("LuaSourceContainer") then
				line ..= "\0" .. string.format("%08x", Trust.hash(inst.Source))
			end
			table.insert(entries, line)
		end
	end
	table.sort(entries)
	return string.format("%08x", Trust.hash(table.concat(entries, "\n")))
end

return Trust
