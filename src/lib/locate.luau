--!strict
-- Query the same files as sourcemap without encoding or returning the whole tree.
local serde = require("@lune/serde")
local path = require("./path")
local project = require("./project")
local snapshot = require("./snapshot")
local vfs = require("./vfs")

type Match = { instance: string, className: string, filePaths: { string } }

local locate = {}
type Result = { count: number, matches: { Match } }

-- Lune encodes empty tables as objects. Both collection fields are always arrays.
function locate.encode(result: Result): string
	if result.count == 0 then
		return '{"count":0,"matches":[]}'
	end
	local json = serde.encode("json", result)
	return (string.gsub(json, '"filePaths":{}', '"filePaths":[]'))
end

function locate.query(projectPath: string?, instance: any, file: any): Result
	if
		(instance == nil) == (file == nil)
		or type(instance or file) ~= "string"
		or (instance or file) == ""
	then
		error("provide exactly one non-empty string: instance or file", 0)
	end
	local files = vfs.new()
	local root, proj = snapshot.fromProject(project.locate(projectPath), files, { sourcemapOnly = true })
	local target = if file then path.join(proj.folder, file) else nil
	local matches: { Match } = {}
	local function visit(node: snapshot.Snapshot, name: string)
		local hit = instance == name
		if hit or target then
			local paths: { string } = {}
			for _, source in node.relevantPaths do
				if vfs.isFile(files, source) then
					hit = hit or source == target
					table.insert(paths, path.relative(source, proj.folder))
				end
			end
			if hit then
				table.insert(matches, { instance = name, className = node.className, filePaths = paths })
			end
		end
		for _, child in node.children do
			visit(child, if node == root then child.name else name .. "." .. child.name)
		end
	end
	visit(root, if root.className == "DataModel" then "game" else root.name)
	return { count = #matches, matches = matches }
end

return locate
