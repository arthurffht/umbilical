--!strict
-- Writes output files whole, so a reader (Studio, luau-lsp, a test) never sees half of one: the contents go to
-- `<file>.tmp` next to the file, which is then renamed over it. Watchers ignore both paths (`output.paths`).

local fs = require("@lune/fs")

local pathLib = require("./path")

local output = {}

function output.tempPath(filePath: string): string
	return filePath .. ".tmp"
end

-- The output file and its temporary file, lower case, for a watcher's ignore set.
function output.paths(filePath: string): { [string]: boolean }
	return { [string.lower(filePath)] = true, [string.lower(output.tempPath(filePath))] = true }
end

function output.write(filePath: string, contents: string)
	local parent = pathLib.parent(filePath)
	if parent ~= "." and not fs.isDir(parent) then
		fs.writeDir(parent)
	end
	local tmp = output.tempPath(filePath)
	local staged = pcall(fs.writeFile, tmp, contents)
	if staged and pcall(fs.move, tmp, filePath, true) then
		return
	end
	-- The folder refuses new files, or another program holds the file open without allowing a rename
	-- (Windows): write it in place, as before.
	if staged then
		pcall(fs.removeFile, tmp)
	end
	fs.writeFile(filePath, contents)
end

return output
