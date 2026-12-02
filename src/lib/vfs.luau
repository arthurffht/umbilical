--!strict
-- Cached view of the file system for one snapshot. Each folder is listed once and existence checks are answered
-- from the listing: a Lune fs call costs about 0.05 ms, and a project asks for about ten files per instance that
-- do not exist (init scripts, meta files). Windows names are case-insensitive, so the check is too.

local fs = require("@lune/fs")

local pathLib = require("./path")

local vfs = {}

export type Listing = {
	names: { string },
	lower: { [string]: boolean },
}

export type Kind = "file" | "dir" | "none"

export type Vfs = {
	listings: { [string]: Listing },
	unreadable: { [string]: boolean },
	kinds: { [string]: Kind },
}

function vfs.new(): Vfs
	return { listings = {}, unreadable = {}, kinds = {} }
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
		self.unreadable[folder] = true
		return nil
	end
	table.sort(names)
	local lower: { [string]: boolean } = {}
	for _, name in names do
		lower[string.lower(name)] = true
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
		if fs.isDir(target) then
			result = "dir"
		elseif fs.isFile(target) then
			result = "file"
		else
			result = "none"
		end
	else
		local list = listing(self, parent)
		if not list or not list.lower[string.lower(pathLib.fileName(target))] then
			result = "none"
		elseif fs.isDir(target) then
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
		error(`cannot read folder {pathLib.display(folder)}`, 0)
	end
	return list.names
end

function vfs.readDirListing(self: Vfs, folder: string): Listing
	local list = listing(self, folder)
	if not list then
		error(`cannot read folder {pathLib.display(folder)}`, 0)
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
	local result: Kind = if fs.isDir(target) then "dir" else "file"
	self.kinds[target] = result
	return result
end

function vfs.markNone(self: Vfs, target: string)
	if not self.kinds[target] then
		self.kinds[target] = "none"
	end
end

function vfs.isFileInListing(self: Vfs, list: Listing, lowerName: string, target: string): boolean
	if not list.lower[lowerName] then
		self.kinds[target] = "none"
		return false
	end
	local cached = self.kinds[target]
	if cached then
		return cached == "file"
	end
	local result: Kind = if fs.isDir(target) then "dir" else "file"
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
