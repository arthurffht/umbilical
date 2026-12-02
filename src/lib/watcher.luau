--!strict
-- Native file watching. Lune has no watch API, so a tiny C# program (ReadDirectoryChangesW through .NET's
-- FileSystemWatcher) does it: no idle CPU, about 13 MB of RAM, a change seen in about 1 ms (docs/spike.md).
--
-- Its source is embedded here and compiled once with the csc.exe that ships with Windows (.NET Framework 4.x)
-- into %LOCALAPPDATA%\Umbilical, named by the hash of the source: umbilical.exe stays a single file.

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local pathLib = require("./path")

local watcher = {}

-- Prints "ready", then one line per change: "<Kind>|<full path>" with Kind Created, Changed, Deleted or Renamed
-- (one line for the old name, one for the new), and "Overflow|<root>" when events were lost. Takes the roots to
-- watch as arguments. Exits when its stdin closes, so it never outlives Umbilical.
watcher.SOURCE = [==[
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

class UmbilicalWatch
{
    static readonly object Gate = new object();

    static void Emit(string kind, string path)
    {
        lock (Gate)
        {
            Console.Out.Write(kind + "|" + path + "\n");
            Console.Out.Flush();
        }
    }

    static int Main(string[] args)
    {
        Console.OutputEncoding = new UTF8Encoding(false);
        var watchers = new List<FileSystemWatcher>();
        foreach (string root in args)
        {
            var w = new FileSystemWatcher(root);
            w.IncludeSubdirectories = true;
            w.NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite
                | NotifyFilters.Size;
            w.InternalBufferSize = 65536;
            FileSystemEventHandler changed = (sender, e) => Emit(e.ChangeType.ToString(), e.FullPath);
            w.Changed += changed;
            w.Created += changed;
            w.Deleted += changed;
            w.Renamed += (sender, e) => { Emit("Renamed", e.OldFullPath); Emit("Renamed", e.FullPath); };
            string overflowRoot = root;
            w.Error += (sender, e) => Emit("Overflow", overflowRoot);
            w.EnableRaisingEvents = true;
            watchers.Add(w);
        }
        Emit("ready", "");
        while (Console.In.ReadLine() != null) { }
        return 0;
    }
}
]==]

export type Event = {
	kind: string,
	path: string,
}

export type Watcher = {
	-- Kills the watcher process.
	stop: () -> (),
}

local CSC = "Microsoft.NET/Framework64/v4.0.30319/csc.exe"

local function cacheFolder(): string
	local base = process.env.LOCALAPPDATA or process.env.TEMP or "."
	return pathLib.join(base, "Umbilical")
end

-- The compiled watcher, built on first use. Returns its path.
function watcher.executable(): string
	local hash = string.sub(serde.hash("sha256", watcher.SOURCE), 1, 12)
	local folder = cacheFolder()
	local exe = pathLib.join(folder, `umbilical-watch-{hash}.exe`)
	if fs.isFile(exe) then
		return exe
	end
	local csc = pathLib.join(process.env.WINDIR or "C:/Windows", CSC)
	if not fs.isFile(csc) then
		error(`cannot build the file watcher: {csc} not found (it ships with Windows 10 and 11)`, 0)
	end
	if not fs.isDir(folder) then
		fs.writeDir(folder)
	end
	local source = pathLib.join(folder, `umbilical-watch-{hash}.cs`)
	fs.writeFile(source, watcher.SOURCE)
	local result = process.exec(csc, {
		"-nologo",
		"-optimize",
		"-out:" .. string.gsub(exe, "/", "\\"),
		(string.gsub(source, "/", "\\")),
	})
	pcall(fs.removeFile, source)
	if not result.ok then
		error(`cannot build the file watcher with csc.exe:\n{result.stdout}{result.stderr}`, 0)
	end
	return exe
end

-- Watches `roots` (absolute folders) and calls `onEvent` for every change, from its own thread. Yields until the
-- watcher is ready.
function watcher.start(roots: { string }, onEvent: (Event) -> ()): Watcher
	local args: { string } = {}
	for _, root in roots do
		table.insert(args, (string.gsub(root, "/", "\\")))
	end
	local child = process.create(watcher.executable(), args)
	local ready = false
	local stopped = false
	local pending = ""

	task.spawn(function()
		while true do
			local chunk = child.stdout:read()
			if chunk == nil or chunk == "" then
				break
			end
			pending ..= chunk
			while true do
				local newline = string.find(pending, "\n", 1, true)
				if not newline then
					break
				end
				local line = string.gsub(string.sub(pending, 1, newline - 1), "\r$", "")
				pending = string.sub(pending, newline + 1)
				local kind, full = string.match(line, "^(%a+)|(.*)$")
				if kind == "ready" then
					ready = true
				elseif kind and full then
					onEvent({ kind = kind, path = pathLib.normalize(full) })
				end
			end
		end
		if not stopped then
			ready = true
			onEvent({ kind = "Stopped", path = "" })
		end
	end)

	local started = os.clock()
	while not ready do
		if os.clock() - started > 10 then
			child:kill()
			error("the file watcher did not start within 10 s", 0)
		end
		task.wait(0.01)
	end
	return {
		stop = function()
			stopped = true
			child:kill()
		end,
	}
end

return watcher
