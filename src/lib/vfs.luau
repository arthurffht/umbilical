--!strict
-- Cached view of the file system for one snapshot. Each folder is listed once and existence checks are answered
-- from the listing: a Lune fs call costs about 0.05 ms, and a project asks for about ten files per instance that
-- do not exist (init scripts, meta files). The check ignores case where the file system does (Windows, macOS) and
-- not on Linux, where `Init.luau` is a module named Init, not a folder's init script, as in Rojo on Linux.

local fs = require("@lune/fs")
local process = require("@lune/process")

local pathLib = require("./path")

local vfs = {}

export type Listing = {
	names: { string },
	-- The names folded by `vfs.fold`.
	lower: { [string]: boolean },
}

export type Kind = "file" | "dir" | "none"

export type Vfs = {
	listings: { [string]: Listing },
	-- Folders that could not be listed, and why.
	unreadable: { [string]: string },
	kinds: { [string]: Kind },
}

local CASE_SENSITIVE = process.os == "linux"

-- A file name as listings compare it: in lower case, except on Linux.
function vfs.fold(name: string): string
	return if CASE_SENSITIVE then name else string.lower(name)
end

function vfs.new(): Vfs
	return { listings = {}, unreadable = {}, kinds = {} }
end

-- Why a file system call on `target` failed, for an error message. A folder linked into one of its own parents
-- makes an endless path, which the system cuts off after some dozens of links.
local function failure(target: string, err: unknown): string
	local message = string.match(tostring(err), "^[^\r\n]*") or ""
	local code = tonumber(string.match(message, "os error (%d+)"))
	if code == 1921 or (code == 40 and process.os == "linux") or (code == 62 and process.os == "macos") then
		-- The start of the path shows the link that repeats.
		local shown = pathLib.display(target)
		if #shown > 120 then
			shown = string.sub(shown, 1, 120) .. "..."
		end
		return `{shown}: too many links in a row (does a linked folder lead back to a folder that contains it?)`
	end
	return `{pathLib.display(target)}: {message}`
end

-- Reads a file; an error names it (a file can vanish between a listing and its reading while serving).
function vfs.readFile(filePath: string): string
	local ok, contents = pcall(fs.readFile, filePath)
	if not ok then
		error(failure(filePath, contents), 0)
	end
	return contents
end

-- Whether an entry is a folder, with a readable error when the system cannot tell.
local function isDir(target: string): boolean
	local ok, result = pcall(fs.isDir, target)
	if not ok then
		error(failure(target, result), 0)
	end
	return result
end

local function listing(self: Vfs, folder: string): Listing?
	local cached = self.listings[folder]
	if cached then
		return cached
	elseif self.unreadable[folder] then
		return nil
	end
	local ok, names = pcall(fs.readDir, folder)
	if not ok then
		self.unreadable[folder] = failure(folder, names)
		return nil
	end
	table.sort(names)
	local lower: { [string]: boolean } = {}
	for _, name in names do
		lower[vfs.fold(name)] = true
	end
	local result = { names = names, lower = lower }
	self.listings[folder] = result
	return result
end

local function kind(self: Vfs, target: string): Kind
	local cached = self.kinds[target]
	if cached then
		return cached :: Kind
	end
	local parent = pathLib.parent(target)
	local result: Kind
	if parent == target or parent == "." then
		if isDir(target) then
			result = "dir"
		elseif fs.isFile(target) then
			result = "file"
		else
			result = "none"
		end
	else
		local list = listing(self, parent)
		if not list or not list.lower[vfs.fold(pathLib.fileName(target))] then
			result = "none"
		elseif isDir(target) then
			result = "dir"
		else
			result = "file"
		end
	end
	self.kinds[target] = result
	return result
end

-- Entry names of a folder, sorted by bytes (as Rojo's memofs sorts them).
function vfs.readDir(self: Vfs, folder: string): { string }
	local list = listing(self, folder)
	if not list then
		error(`cannot read folder {self.unreadable[folder] or pathLib.display(folder)}`, 0)
	end
	return list.names
end

function vfs.readDirListing(self: Vfs, folder: string): Listing
	local list = listing(self, folder)
	if not list then
		error(`cannot read folder {self.unreadable[folder] or pathLib.display(folder)}`, 0)
	end
	return list
end

function vfs.list(self: Vfs, folder: string): Listing?
	return listing(self, folder)
end

-- Kind of a known entry returned by readDir (avoids parent/fileName/lower work).
function vfs.entryKind(self: Vfs, target: string): Kind
	local cached = self.kinds[target]
	if cached then
		return cached :: Kind
	end
	local result: Kind = if isDir(target) then "dir" else "file"
	self.kinds[target] = result
	return result
end

function vfs.markNone(self: Vfs, target: string)
	if not self.kinds[target] then
		self.kinds[target] = "none"
	end
end

function vfs.isFileInListing(self: Vfs, list: Listing, foldedName: string, target: string): boolean
	if not list.lower[foldedName] then
		self.kinds[target] = "none"
		return false
	end
	local cached = self.kinds[target]
	if cached then
		return cached == "file"
	end
	local result: Kind = if isDir(target) then "dir" else "file"
	self.kinds[target] = result
	return result == "file"
end

function vfs.isFile(self: Vfs, target: string): boolean
	return kind(self, target) == "file"
end

function vfs.isDir(self: Vfs, target: string): boolean
	return kind(self, target) == "dir"
end

return vfs
