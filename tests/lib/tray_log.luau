--!strict
-- Follows the status icon of an `umbilical serve` or `--watch` command started with `UMBILICAL_TRAY_TEST`
-- (src/lib/tray.luau): the helper runs in its test mode, every line to and from it is in <dir>/tray.log, and lines
-- written to <dir>/clicks reach it.

local fs = require("@lune/fs")
local task = require("@lune/task")

local trayLog = {}

export type TrayLog = {
	-- Environment variables for the command.
	env: { [string]: string },
	-- Waits for a line of the helper starting with `prefix`, after the one the previous call found.
	expect: (prefix: string, timeout: number?) -> boolean,
	-- Waits for a line of the helper starting with `prefix`, anywhere in the log.
	has: (prefix: string, timeout: number?) -> boolean,
	-- How many logged lines start with `prefix` ("< " from the helper, "> " to it).
	count: (prefix: string) -> number,
	text: () -> string,
	-- Clicks a menu entry of the helper.
	click: (choice: string) -> (),
}

local function startsWith(text: string, prefix: string): boolean
	return string.sub(text, 1, #prefix) == prefix
end

function trayLog.new(dir: string): TrayLog
	if fs.isDir(dir) then
		fs.removeDir(dir)
	end
	fs.writeDir(dir)
	local cursor = 0

	local function lines(): { string }
		local ok, text = pcall(fs.readFile, `{dir}/tray.log`)
		local found: { string } = {}
		if ok then
			-- Only whole lines: the file may be being written.
			for line in string.gmatch(text, "([^\n]*)\n") do
				table.insert(found, line)
			end
		end
		return found
	end

	local function count(prefix: string): number
		local total = 0
		for _, line in lines() do
			if startsWith(line, prefix) then
				total += 1
			end
		end
		return total
	end

	return {
		env = { UMBILICAL_TRAY_TEST = dir, UMBILICAL_NO_TRAY = "0" },
		expect = function(prefix: string, timeout: number?): boolean
			local started = os.clock()
			while true do
				local all = lines()
				for index = cursor + 1, #all do
					if startsWith(all[index], "< " .. prefix) then
						cursor = index
						return true
					end
				end
				if os.clock() - started > (timeout or 10) then
					return false
				end
				task.wait(0.02)
			end
		end,
		has = function(prefix: string, timeout: number?): boolean
			local started = os.clock()
			while count("< " .. prefix) == 0 do
				if os.clock() - started > (timeout or 10) then
					return false
				end
				task.wait(0.02)
			end
			return true
		end,
		count = count,
		text = function(): string
			return "\n" .. table.concat(lines(), "\n")
		end,
		click = function(choice: string)
			local path = `{dir}/clicks`
			local pending = if fs.isFile(path) then fs.readFile(path) else ""
			fs.writeFile(path, `{pending}click|{choice}\n`)
		end,
	}
end

return trayLog
