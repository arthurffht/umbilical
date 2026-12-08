--!strict
-- Snapshot middleware for .csv files and init.csv folders (Rojo 7.7.1, src/snapshot_middleware/csv.rs).
-- Produces a LocalizationTable whose Contents property is the JSON array Rojo writes.

local serde = require("@lune/serde")

local pathLib = require("../path")
local vfsLib = require("../vfs")
local common = require("./common")

local csvMiddleware = {}

local function parseCsv(contents: string, label: string): { { string } }
	local len = #contents
	local pos = 1
	local records: { { string } } = {}

	while pos <= len do
		local b = string.byte(contents, pos)
		-- Skip completely empty lines outside quotes (matching Rust's csv crate).
		if b == 10 then
			pos += 1
			continue
		elseif b == 13 then
			if string.byte(contents, pos + 1) == 10 then
				pos += 2
			else
				pos += 1
			end
			continue
		end

		local row: { string } = {}
		while true do
			local fieldStart = pos
			local ch = string.byte(contents, pos)
			if ch == 34 then -- '"' quoted field
				pos += 1
				local parts: { string } = {}
				local sliceStart = pos
				local closed = false
				while pos <= len do
					local c = string.byte(contents, pos)
					if c == 34 then
						if string.byte(contents, pos + 1) == 34 then
							if sliceStart < pos then
								table.insert(parts, string.sub(contents, sliceStart, pos - 1))
							end
							table.insert(parts, '"')
							pos += 2
							sliceStart = pos
						else
							if sliceStart < pos then
								table.insert(parts, string.sub(contents, sliceStart, pos - 1))
							end
							pos += 1
							closed = true
							break
						end
					else
						pos += 1
					end
				end
				if not closed then
					common.fail(`{label}: unclosed quoted field in CSV`)
				end
				table.insert(row, table.concat(parts))
				-- After a closing quote, expect ',', newline, or EOF (csv crate also allows trailing chars up to delimiter).
				while pos <= len do
					local after = string.byte(contents, pos)
					if after == 44 or after == 10 or after == 13 then
						break
					end
					pos += 1
				end
			else
				while pos <= len do
					local c = string.byte(contents, pos)
					if c == 44 or c == 10 or c == 13 then
						break
					end
					pos += 1
				end
				table.insert(row, string.sub(contents, fieldStart, pos - 1))
			end

			local sep = string.byte(contents, pos)
			if sep == 44 then -- ','
				pos += 1
				-- Trailing comma at EOF or EOL produces a trailing empty field.
				if pos > len then
					table.insert(row, "")
					break
				end
			elseif sep == 13 then
				if string.byte(contents, pos + 1) == 10 then
					pos += 2
				else
					pos += 1
				end
				break
			elseif sep == 10 then
				pos += 1
				break
			else
				break
			end
		end

		table.insert(records, row)
	end

	return records
end

local function convertLocalizationCsv(contents: string, label: string): string
	local records = parseCsv(contents, label)
	if #records == 0 then
		return "[]"
	end

	local headers = records[1]
	local headerCount = #headers
	local jsonEntries: { string } = {}

	for rowIndex = 2, #records do
		local record = records[rowIndex]
		if #record ~= headerCount then
			common.fail(`{label}: CSV error: record {rowIndex} has {#record} fields, expected {headerCount}`)
		end

		local key: string? = nil
		local context: string? = nil
		local example: string? = nil
		local source: string? = nil
		local values: { [string]: string } = {}

		for col = 1, headerCount do
			local header = headers[col]
			local value = record[col]
			if header == "" or value == "" then
				continue
			end
			if header == "Key" then
				key = value
			elseif header == "Source" then
				source = value
			elseif header == "Context" then
				context = value
			elseif header == "Example" then
				example = value
			else
				values[header] = value
			end
		end

		if key == nil and source == nil then
			continue
		end

		-- Match Rojo's LocalizationEntry serde field order: key, context, example, source, values.
		local fields: { string } = {}
		if key ~= nil then
			table.insert(fields, `"key":{serde.encode("json", key)}`)
		end
		if context ~= nil then
			table.insert(fields, `"context":{serde.encode("json", context)}`)
		end
		if example ~= nil then
			table.insert(fields, `"example":{serde.encode("json", example)}`)
		end
		if source ~= nil then
			table.insert(fields, `"source":{serde.encode("json", source)}`)
		end

		local langKeys: { string } = {}
		for lang in values do
			table.insert(langKeys, lang)
		end
		table.sort(langKeys)
		local valuePairs: { string } = {}
		for _, lang in langKeys do
			table.insert(valuePairs, `{serde.encode("json", lang)}:{serde.encode("json", values[lang])}`)
		end
		table.insert(fields, `"values":\{{table.concat(valuePairs, ",")}}`)

		table.insert(jsonEntries, `\{{table.concat(fields, ",")}}`)
	end

	return `[{table.concat(jsonEntries, ",")}]`
end

function csvMiddleware.convertContents(filePath: string): string
	local contents = vfsLib.readFile(filePath)
	local label = pathLib.display(filePath)
	if not utf8.len(contents) then
		common.fail(`{label}: not valid UTF-8`)
	end
	if string.sub(contents, 1, 3) == "\239\187\191" then
		contents = string.sub(contents, 4)
	end
	return convertLocalizationCsv(contents, label)
end

function csvMiddleware.snapshot(context: common.Context, filePath: string, name: string): common.Snapshot?
	local result = common.new(name, "LocalizationTable", { filePath })
	if not context.sourcemapOnly then
		result.properties.Contents = csvMiddleware.convertContents(filePath)
	end
	common.applyAdjacentMeta(context, result, filePath, name)
	return result
end

return csvMiddleware
