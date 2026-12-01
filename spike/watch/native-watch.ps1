param([Parameter(Mandatory)] [string]$Root)
# Native file watching (ReadDirectoryChangesW through .NET FileSystemWatcher): prints one line per change,
# "<ChangeType>|<relative path>", and costs no CPU while nothing changes.
$watcher = New-Object System.IO.FileSystemWatcher $Root
$watcher.IncludeSubdirectories = $true
$watcher.NotifyFilter = [IO.NotifyFilters]'FileName, DirectoryName, LastWrite'
$watcher.InternalBufferSize = 65536
$queue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
$action = { $Event.MessageData.Enqueue("$($EventArgs.ChangeType)|$($EventArgs.Name)") }
foreach ($name in 'Changed', 'Created', 'Deleted', 'Renamed') {
    Register-ObjectEvent -InputObject $watcher -EventName $name -MessageData $queue -Action $action | Out-Null
}
$watcher.EnableRaisingEvents = $true
[Console]::Out.WriteLine('ready'); [Console]::Out.Flush()
$line = $null
while ($true) {
    while ($queue.TryDequeue([ref]$line)) { [Console]::Out.WriteLine($line) }
    [Console]::Out.Flush()
    Start-Sleep -Milliseconds 20
}
