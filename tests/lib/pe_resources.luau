--!strict
-- Minimal PE resource reader for verifying Windows icon and VERSIONINFO resources in tests.

local fs = require("@lune/fs")

local peResources = {}

export type IconEntry = {
	width: number,
	height: number,
	id: number,
	data: string,
}

export type ParsedResources = {
	iconGroups: { [number]: { IconEntry } },
	icons: { [number]: string },
	versionStrings: { [string]: string },
	fileVersion: string?,
	productVersion: string?,
}

local function align4(offset: number): number
	local rem = offset % 4
	return if rem == 0 then offset else offset + (4 - rem)
end

local function decodeUtf16Z(bytes: string, offset: number, maxEnd: number): (string, number)
	local chars: { string } = {}
	local pos = offset
	while pos + 1 <= maxEnd do
		local code = string.unpack("<I2", bytes, pos)
		pos += 2
		if code == 0 then
			break
		end
		if code < 0x80 then
			table.insert(chars, string.char(code))
		else
			table.insert(chars, utf8.char(code))
		end
	end
	return table.concat(chars), pos
end

local function parseVersionInfo(data: string): ({ [string]: string }, string?, string?)
	local strings: { [string]: string } = {}
	if #data < 6 then
		return strings, nil, nil
	end

	local function readNode(pos: number): (number, number, number, string, number)
		local wLength, wValueLength, wType = string.unpack("<I2I2I2", data, pos)
		local key, afterKey = decodeUtf16Z(data, pos + 6, pos + wLength - 1)
		local valPos = align4(afterKey - 1) + 1
		return wLength, wValueLength, wType, key, valPos
	end

	local rootLen, rootValLen, _, rootKey, rootValPos = readNode(1)
	if rootKey ~= "VS_VERSION_INFO" or rootValLen < 52 then
		return strings, nil, nil
	end

	local sig = string.unpack("<I4", data, rootValPos)
	if sig ~= 0xFEEF04BD then
		return strings, nil, nil
	end
	local fMs, fLs, pMs, pLs = string.unpack("<I4I4I4I4", data, rootValPos + 8)
	local fileVer = string.format(
		"%d.%d.%d.%d",
		bit32.rshift(fMs, 16),
		bit32.band(fMs, 0xFFFF),
		bit32.rshift(fLs, 16),
		bit32.band(fLs, 0xFFFF)
	)
	local prodVer = string.format(
		"%d.%d.%d.%d",
		bit32.rshift(pMs, 16),
		bit32.band(pMs, 0xFFFF),
		bit32.rshift(pLs, 16),
		bit32.band(pLs, 0xFFFF)
	)

	local childPos = align4((rootValPos - 1) + rootValLen) + 1
	local rootEnd = rootLen
	while childPos <= rootEnd do
		local cLen, cValLen, _, cKey, cValPos = readNode(childPos)
		if cLen == 0 then
			break
		end
		if cKey == "StringFileInfo" then
			local tblPos = align4((cValPos - 1) + cValLen) + 1
			local sfiEnd = childPos + cLen - 1
			while tblPos <= sfiEnd do
				local tLen, tValLen, _, _, tValPos = readNode(tblPos)
				if tLen == 0 then
					break
				end
				local strPos = align4((tValPos - 1) + tValLen) + 1
				local tblEnd = tblPos + tLen - 1
				while strPos <= tblEnd do
					local sLen, sValLen, sType, sKey, sValPos = readNode(strPos)
					if sLen == 0 then
						break
					end
					if sType == 1 and sValLen > 0 then
						local valEnd = math.min(sValPos + sValLen * 2 - 1, strPos + sLen - 1)
						local valStr = decodeUtf16Z(data, sValPos, valEnd)
						strings[sKey] = valStr
					end
					strPos = align4(strPos - 1 + sLen) + 1
				end
				tblPos = align4(tblPos - 1 + tLen) + 1
			end
		end
		childPos = align4(childPos - 1 + cLen) + 1
	end

	return strings, fileVer, prodVer
end

function peResources.read(exePath: string): ParsedResources
	local bytes = fs.readFile(exePath)
	assert(#bytes >= 0x40 and string.sub(bytes, 1, 2) == "MZ", `{exePath}: not a PE executable`)
	local peOff = string.unpack("<I4", bytes, 0x3C + 1)
	assert(string.sub(bytes, peOff + 1, peOff + 4) == "PE\0\0", `{exePath}: invalid PE signature`)

	local numSec = string.unpack("<I2", bytes, peOff + 6 + 1)
	local optSize = string.unpack("<I2", bytes, peOff + 20 + 1)
	local magicOpt = string.unpack("<I2", bytes, peOff + 24 + 1)
	local ddOff = peOff + 24 + (if magicOpt == 0x20B then 112 else 96)
	local rsrcRva = string.unpack("<I4", bytes, ddOff + 2 * 8 + 1)
	local rsrcSize = string.unpack("<I4", bytes, ddOff + 2 * 8 + 4 + 1)
	assert(rsrcRva ~= 0 and rsrcSize ~= 0, `{exePath}: missing PE resource directory`)

	local sections: { { vSize: number, vAddr: number, rawSize: number, rawPtr: number } } = {}
	local secStart = peOff + 24 + optSize
	for i = 0, numSec - 1 do
		local off = secStart + i * 40
		table.insert(sections, {
			vSize = string.unpack("<I4", bytes, off + 8 + 1),
			vAddr = string.unpack("<I4", bytes, off + 12 + 1),
			rawSize = string.unpack("<I4", bytes, off + 16 + 1),
			rawPtr = string.unpack("<I4", bytes, off + 20 + 1),
		})
	end

	local function rvaToOff(rva: number): number
		for _, s in sections do
			local span = math.max(s.vSize, s.rawSize)
			if rva >= s.vAddr and rva < s.vAddr + span then
				return s.rawPtr + (rva - s.vAddr)
			end
		end
		error(`{exePath}: RVA 0x{string.format("%x", rva)} outside PE sections`, 0)
	end

	local rsrcBase = rvaToOff(rsrcRva)
	local function readDir(dirOff: number)
		local named = string.unpack("<I2", bytes, rsrcBase + dirOff + 12 + 1)
		local idCount = string.unpack("<I2", bytes, rsrcBase + dirOff + 14 + 1)
		local entries: { { isNamed: boolean, id: number, isSubdir: boolean, offset: number } } = {}
		for i = 0, named + idCount - 1 do
			local eOff = rsrcBase + dirOff + 16 + i * 8
			local nameOrId = string.unpack("<I4", bytes, eOff + 1)
			local offToData = string.unpack("<I4", bytes, eOff + 4 + 1)
			table.insert(entries, {
				isNamed = nameOrId >= 0x80000000,
				id = if nameOrId >= 0x80000000 then nameOrId - 0x80000000 else nameOrId,
				isSubdir = offToData >= 0x80000000,
				offset = if offToData >= 0x80000000 then offToData - 0x80000000 else offToData,
			})
		end
		return entries
	end

	local icons: { [number]: string } = {}
	local rawGroups: { [number]: string } = {}
	local rawVersion: string? = nil

	for _, t in readDir(0) do
		if not t.isNamed and t.isSubdir then
			for _, n in readDir(t.offset) do
				if not n.isNamed and n.isSubdir then
					for _, l in readDir(n.offset) do
						if not l.isSubdir then
							local dOff = rsrcBase + l.offset
							local dataRva = string.unpack("<I4", bytes, dOff + 1)
							local size = string.unpack("<I4", bytes, dOff + 4 + 1)
							local fOff = rvaToOff(dataRva)
							local data = string.sub(bytes, fOff + 1, fOff + size)
							if t.id == 3 then
								icons[n.id] = data
							elseif t.id == 14 then
								rawGroups[n.id] = data
							elseif t.id == 16 then
								rawVersion = data
							end
						end
					end
				end
			end
		end
	end

	local iconGroups: { [number]: { IconEntry } } = {}
	for groupId, grpData in rawGroups do
		assert(#grpData >= 6, `{exePath}: RT_GROUP_ICON #{groupId} truncated`)
		local reserved, resType, count = string.unpack("<I2I2I2", grpData, 1)
		assert(reserved == 0 and resType == 1, `{exePath}: RT_GROUP_ICON #{groupId} invalid header`)
		assert(#grpData >= 6 + count * 14, `{exePath}: RT_GROUP_ICON #{groupId} entries truncated`)
		local entries: { IconEntry } = {}
		for idx = 0, count - 1 do
			local eo = 6 + idx * 14 + 1
			local w, h, _, _, _, _, bsz, nid = string.unpack("<BBBBI2I2I4I2", grpData, eo)
			local iconBytes = icons[nid]
			assert(iconBytes ~= nil, `{exePath}: missing RT_ICON #{nid} referenced by group #{groupId}`)
			assert(#iconBytes == bsz, `{exePath}: RT_ICON #{nid} size {#iconBytes} != {bsz}`)
			table.insert(entries, {
				width = if w == 0 then 256 else w,
				height = if h == 0 then 256 else h,
				id = nid,
				data = iconBytes,
			})
		end
		iconGroups[groupId] = entries
	end

	local versionStrings: { [string]: string } = {}
	local fileVersion: string? = nil
	local productVersion: string? = nil
	if rawVersion then
		versionStrings, fileVersion, productVersion = parseVersionInfo(rawVersion)
	end

	return {
		iconGroups = iconGroups,
		icons = icons,
		versionStrings = versionStrings,
		fileVersion = fileVersion,
		productVersion = productVersion,
	}
end

return peResources
