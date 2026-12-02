--!strict
-- Splits a binary place or model file (.rbxl, .rbxm) into its chunks, decompressed, to locate a byte difference
-- that the structural comparison cannot see (for example the order of entries inside a property).

local serde = require("@lune/serde")

local chunks = {}

export type Chunk = {
	name: string,
	-- For PROP chunks: class index and property name; for INST: class index and class name.
	label: string,
	data: string,
}

local function u32(data: string, offset: number): number
	return (string.unpack("<I4", data, offset))
end

-- Raw LZ4 block (no frame), which is what Roblox files hold; Lune's serde only reads LZ4 frames.
local function lz4Block(input: string, size: number): string
	local out = buffer.create(size)
	local o = 0
	local i = 1
	local n = #input
	while i <= n do
		local token = string.byte(input, i)
		i += 1
		local literals = bit32.rshift(token, 4)
		if literals == 15 then
			repeat
				local extra = string.byte(input, i)
				i += 1
				literals += extra
			until extra ~= 255
		end
		buffer.writestring(out, o, string.sub(input, i, i + literals - 1))
		o += literals
		i += literals
		if i > n then
			break
		end
		local distance = string.byte(input, i) + string.byte(input, i + 1) * 256
		i += 2
		local length = bit32.band(token, 15)
		if length == 15 then
			repeat
				local extra = string.byte(input, i)
				i += 1
				length += extra
			until extra ~= 255
		end
		length += 4
		for _ = 1, length do
			buffer.writeu8(out, o, buffer.readu8(out, o - distance))
			o += 1
		end
	end
	return buffer.tostring(out)
end

local function decompress(raw: string, size: number): string
	if string.sub(raw, 1, 4) == "\40\181\47\253" then
		return serde.decompress("zstd", raw)
	end
	return lz4Block(raw, size)
end

function chunks.read(contents: string): { Chunk }
	assert(string.sub(contents, 1, 8) == "<roblox!", "not a binary place or model file")
	local out: { Chunk } = {}
	local offset = 33
	while offset <= #contents do
		local name = string.gsub(string.sub(contents, offset, offset + 3), "%z", "")
		local compressed = u32(contents, offset + 4)
		local size = u32(contents, offset + 8)
		offset += 16
		local data: string
		if compressed == 0 then
			data = string.sub(contents, offset, offset + size - 1)
			offset += size
		else
			data = decompress(string.sub(contents, offset, offset + compressed - 1), size)
			offset += compressed
		end
		local label = name
		if name == "PROP" then
			local nameLength = u32(data, 5)
			label = `PROP {u32(data, 1)} {string.sub(data, 9, 8 + nameLength)}`
		elseif name == "INST" then
			local nameLength = u32(data, 5)
			label = `INST {u32(data, 1)} {string.sub(data, 9, 8 + nameLength)}`
		end
		table.insert(out, { name = name, label = label, data = data })
		if name == "END" then
			break
		end
	end
	return out
end

-- The labels of chunks that differ, or are only in one file.
function chunks.diff(contentsA: string, contentsB: string): { string }
	local a = chunks.read(contentsA)
	local b = chunks.read(contentsB)
	local out: { string } = {}
	local byLabel: { [string]: Chunk } = {}
	for _, chunk in b do
		byLabel[chunk.label] = chunk
	end
	for i, chunk in a do
		local other = byLabel[chunk.label]
		if not other then
			table.insert(out, `{chunk.label}: only in A`)
		elseif other.data ~= chunk.data then
			table.insert(out, `{chunk.label}: {#chunk.data} ~= {#other.data} bytes`)
		elseif b[i] == nil or b[i].label ~= chunk.label then
			table.insert(out, `{chunk.label}: at a different position`)
		end
		byLabel[chunk.label] = nil
	end
	for label in byLabel do
		table.insert(out, `{label}: only in B`)
	end
	return out
end

return chunks
