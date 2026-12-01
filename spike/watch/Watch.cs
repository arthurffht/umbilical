// Spike D3: a tiny native file watcher (ReadDirectoryChangesW through .NET FileSystemWatcher).
// Built with the C# compiler that ships with Windows 10/11 (.NET Framework 4.x, csc.exe); no install needed.
// Prints "ready", then one line per change: "<ChangeType>|<relative path>" ("Renamed|<old>|<new>",
// "Overflow|" when the buffer overflowed and a full rescan is needed). Exits when its stdin closes (parent gone).
using System;
using System.IO;

class UmbilicalWatch
{
    static readonly object Gate = new object();

    static void Emit(string line)
    {
        lock (Gate)
        {
            Console.Out.WriteLine(line);
            Console.Out.Flush();
        }
    }

    static int Main(string[] args)
    {
        string root = args.Length > 0 ? args[0] : ".";
        FileSystemWatcher watcher = new FileSystemWatcher(root);
        watcher.IncludeSubdirectories = true;
        watcher.NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite;
        watcher.InternalBufferSize = 65536;
        FileSystemEventHandler changed = (sender, e) => Emit(e.ChangeType + "|" + e.Name);
        watcher.Changed += changed;
        watcher.Created += changed;
        watcher.Deleted += changed;
        watcher.Renamed += (sender, e) => Emit("Renamed|" + e.OldName + "|" + e.Name);
        watcher.Error += (sender, e) => Emit("Overflow|");
        watcher.EnableRaisingEvents = true;
        Emit("ready");
        while (Console.In.ReadLine() != null) { }
        return 0;
    }
}
