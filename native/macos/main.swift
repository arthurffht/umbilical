import AppKit
import CoreServices
import Darwin
import Foundation

private let stdoutLock = NSLock()

private func writeFd(_ fd: Int32, _ text: String) {
    let bytes = Array(text.utf8)
    bytes.withUnsafeBufferPointer { buf in
        guard let base = buf.baseAddress else { return }
        var offset = 0
        while offset < buf.count {
            let n = Darwin.write(fd, base.advanced(by: offset), buf.count - offset)
            if n > 0 {
                offset += n
            } else if n < 0 && Darwin.errno == EINTR {
                continue
            } else {
                break
            }
        }
    }
}

func writeStdout(_ text: String) {
    stdoutLock.lock()
    defer { stdoutLock.unlock() }
    writeFd(STDOUT_FILENO, text)
}

func writeStderr(_ text: String) {
    writeFd(STDERR_FILENO, text)
}

// MARK: - watch

private final class WatchState: @unchecked Sendable {
    struct Root {
        let original: String
        let resolved: String
    }

    let roots: [Root]

    init(roots: [String]) {
        self.roots = roots.map { raw in
            let url = URL(fileURLWithPath: raw).standardizedFileURL
            let orig = url.path
            let resolved = url.resolvingSymlinksInPath().path
            return Root(original: orig, resolved: resolved)
        }
    }

    func normalizeOutputPath(_ path: String) -> String {
        for r in roots where r.original != r.resolved {
            if path == r.resolved {
                return r.original
            }
            if path.hasPrefix(r.resolved + "/") {
                return r.original + String(path.dropFirst(r.resolved.count))
            }
        }
        return path
    }

    func matchingRoot(for path: String) -> String {
        for r in roots {
            if path == r.original || path.hasPrefix(r.original + "/") ||
               path == r.resolved || path.hasPrefix(r.resolved + "/") {
                return r.original
            }
        }
        return roots.first?.original ?? path
    }
}

private final class StreamBox: @unchecked Sendable {
    let ref: FSEventStreamRef
    init(_ ref: FSEventStreamRef) { self.ref = ref }
}

private func mapFSEventLines(path: String, flags: FSEventStreamEventFlags, state: WatchState) -> String {
    let outPath = state.normalizeOutputPath(path)
    let overflowMask = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs |
        kFSEventStreamEventFlagUserDropped |
        kFSEventStreamEventFlagKernelDropped
    )
    if (flags & overflowMask) != 0 {
        return "Overflow|\(state.matchingRoot(for: outPath))\n"
    }

    var lines = ""
    let hasRenamed = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed)) != 0
    let hasRemoved = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved)) != 0
    let hasCreated = (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)) != 0
    let changedMask = FSEventStreamEventFlags(
        kFSEventStreamEventFlagItemModified |
        kFSEventStreamEventFlagItemInodeMetaMod |
        kFSEventStreamEventFlagItemXattrMod
    )
    let hasChanged = (flags & changedMask) != 0

    if hasRenamed {
        // Both old (non-existent, Deleted-style) and new paths emit Renamed.
        lines += "Renamed|\(outPath)\n"
    }
    if hasRemoved {
        lines += "Deleted|\(outPath)\n"
    }
    // FSEvents coalesces recent flags on the same path; suppress phantom Created when already removed.
    if hasCreated && (!hasRemoved || FileManager.default.fileExists(atPath: path)) {
        lines += "Created|\(outPath)\n"
    }
    if hasChanged {
        lines += "Changed|\(outPath)\n"
    }
    return lines
}

private func runWatch(_ args: [String]) -> Never {
    if args.isEmpty {
        writeStderr("usage: umbilical-native watch <root>...\n")
        Darwin.exit(1)
    }

    let fm = FileManager.default
    var normalizedRoots: [String] = []
    for raw in args {
        let abs = URL(fileURLWithPath: raw).standardizedFileURL.path
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: abs, isDirectory: &isDir), isDir.boolValue else {
            writeStderr("error: watch root is not a directory: \(raw)\n")
            Darwin.exit(1)
        }
        normalizedRoots.append(abs)
    }

    let state = WatchState(roots: normalizedRoots)
    let statePtr = Unmanaged.passRetained(state).toOpaque()
    var context = FSEventStreamContext(
        version: 0,
        info: statePtr,
        retain: nil,
        release: nil,
        copyDescription: nil
    )

    let callback: FSEventStreamCallback = { _, info, numEvents, eventPathsPtr, eventFlags, _ in
        guard let info else { return }
        let watchState = Unmanaged<WatchState>.fromOpaque(info).takeUnretainedValue()
        let paths = Unmanaged<CFArray>.fromOpaque(eventPathsPtr).takeUnretainedValue() as NSArray
        var out = ""
        for i in 0..<numEvents {
            guard let path = paths[i] as? String else { continue }
            out += mapFSEventLines(path: path, flags: eventFlags[i], state: watchState)
        }
        if !out.isEmpty {
            writeStdout(out)
        }
    }

    let createFlags = FSEventStreamCreateFlags(
        kFSEventStreamCreateFlagFileEvents |
        kFSEventStreamCreateFlagNoDefer |
        kFSEventStreamCreateFlagUseCFTypes
    )

    let watchPaths = state.roots.map { $0.resolved } as CFArray
    guard let stream = FSEventStreamCreate(
        kCFAllocatorDefault,
        callback,
        &context,
        watchPaths,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        0.01,
        createFlags
    ) else {
        writeStderr("error: FSEventStreamCreate failed\n")
        Darwin.exit(1)
    }

    let queue = DispatchQueue(label: "umbilical.fsevents")
    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
        writeStderr("error: FSEventStreamStart failed\n")
        Darwin.exit(1)
    }

    writeStdout("ready|\n")

    let box = StreamBox(stream)
    DispatchQueue.global(qos: .utility).async {
        var buf = [UInt8](repeating: 0, count: 256)
        while true {
            let n = Darwin.read(STDIN_FILENO, &buf, buf.count)
            if n < 0 && Darwin.errno == EINTR {
                continue
            }
            if n <= 0 {
                break
            }
        }
        queue.sync {
            FSEventStreamStop(box.ref)
            FSEventStreamInvalidate(box.ref)
            FSEventStreamRelease(box.ref)
        }
        Darwin.exit(0)
    }

    dispatchMain()
}

// MARK: - studio

private final class ProcessExitBox: @unchecked Sendable {
    var source: DispatchSourceProcess?
}

private func resolveAppBundleURL(_ targetURL: URL) -> URL? {
    if targetURL.pathExtension == "app" {
        return targetURL
    }
    let macOSDir = targetURL.deletingLastPathComponent()
    let contentsDir = macOSDir.deletingLastPathComponent()
    let bundleDir = contentsDir.deletingLastPathComponent()
    if macOSDir.lastPathComponent == "MacOS",
       contentsDir.lastPathComponent == "Contents",
       bundleDir.pathExtension == "app" {
        return bundleDir
    }
    return nil
}

private func runStudio(_ args: [String]) -> Never {
    guard let target = args.first else {
        writeStderr("usage: umbilical-native studio <app-or-binary> <args>...\n")
        Darwin.exit(1)
    }
    let childArgs = Array(args.dropFirst())
    let targetURL = URL(fileURLWithPath: target).standardizedFileURL
    let startTime = Date()

    if let appBundleURL = resolveAppBundleURL(targetURL) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.createsNewApplicationInstance = true
        config.arguments = childArgs

        let box = ProcessExitBox()
        NSWorkspace.shared.openApplication(at: appBundleURL, configuration: config) { app, err in
            if let err {
                writeStderr("error: openApplication failed: \(err.localizedDescription)\n")
                Darwin.exit(2)
            }
            guard let app else {
                writeStderr("error: openApplication returned no app\n")
                Darwin.exit(2)
            }
            let pid = app.processIdentifier
            writeStdout("\(pid)\n")
            _ = app.hide()

            if app.isTerminated {
                let sec = Int(Date().timeIntervalSince(startTime))
                writeStdout("STUDIO exit=0 seconds=\(sec) peakMB=0 hidden=0 focusReturned=0\n")
                Darwin.exit(0)
            }

            let source = DispatchSource.makeProcessSource(
                identifier: pid,
                eventMask: .exit,
                queue: DispatchQueue.main
            )
            box.source = source
            source.setEventHandler {
                box.source?.cancel()
                let sec = Int(Date().timeIntervalSince(startTime))
                writeStdout("STUDIO exit=0 seconds=\(sec) peakMB=0 hidden=0 focusReturned=0\n")
                Darwin.exit(0)
            }
            source.resume()

            if app.isTerminated {
                source.cancel()
                let sec = Int(Date().timeIntervalSince(startTime))
                writeStdout("STUDIO exit=0 seconds=\(sec) peakMB=0 hidden=0 focusReturned=0\n")
                Darwin.exit(0)
            }
        }
        dispatchMain()
    } else {
        let proc = Process()
        proc.executableURL = targetURL
        proc.arguments = childArgs
        do {
            try proc.run()
        } catch {
            writeStderr("error: failed to launch \(target): \(error.localizedDescription)\n")
            Darwin.exit(2)
        }
        writeStdout("\(proc.processIdentifier)\n")
        proc.waitUntilExit()
        let sec = Int(Date().timeIntervalSince(startTime))
        writeStdout("STUDIO exit=\(proc.terminationStatus) seconds=\(sec) peakMB=0 hidden=0 focusReturned=0\n")
        Darwin.exit(proc.terminationStatus)
    }
}

// MARK: - open

private func isCodeLike(_ editor: String) -> Bool {
    let base = URL(fileURLWithPath: editor).deletingPathExtension().lastPathComponent.lowercased()
    return base == "code" || base == "cursor" || base == "windsurf" || base == "codium"
}

private func findExecutableOnPath(_ name: String) -> String? {
    let fm = FileManager.default
    let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
    for dir in pathEnv.split(separator: ":") {
        let candidate = "\(dir)/\(name)"
        if fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
    }
    let common = [
        "/opt/homebrew/bin/\(name)",
        "/usr/local/bin/\(name)",
        "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code",
    ]
    for candidate in common where fm.isExecutableFile(atPath: candidate) {
        return candidate
    }
    return nil
}

private func launchCommand(_ executable: String, arguments: [String]) -> Bool {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    do {
        try proc.run()
        return true
    } catch {
        return false
    }
}

private func runOpen(_ args: [String]) -> Never {
    guard let file = args.first else {
        writeStderr("usage: umbilical-native open <file> [line]\n")
        Darwin.exit(1)
    }
    let line = args.count >= 2 ? args[1] : nil

    if let editor = ProcessInfo.processInfo.environment["UMBILICAL_EDITOR"], !editor.isEmpty {
        let editorArgs: [String]
        if isCodeLike(editor), let line {
            editorArgs = ["-g", "\(file):\(line)"]
        } else {
            editorArgs = [file]
        }
        if editor.contains("/") {
            Darwin.exit(launchCommand(editor, arguments: editorArgs) ? 0 : 1)
        }
        Darwin.exit(launchCommand("/usr/bin/env", arguments: [editor] + editorArgs) ? 0 : 1)
    }

    if let codeBin = findExecutableOnPath("code") {
        let codeArgs = line.map { ["-g", "\(file):\($0)"] } ?? [file]
        if launchCommand(codeBin, arguments: codeArgs) {
            Darwin.exit(0)
        }
    }

    Darwin.exit(launchCommand("/usr/bin/open", arguments: [file]) ? 0 : 1)
}

// MARK: - selftest

private final class SelfTestBox: @unchecked Sendable {
    var events: [String] = []
    let lock = NSLock()
    let state: WatchState

    init(root: String) {
        self.state = WatchState(roots: [root])
    }

    func append(_ line: String) {
        lock.lock()
        events.append(line)
        lock.unlock()
    }

    func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return events.count
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private func runSelfTest() -> Never {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory.appendingPathComponent("umbilical-native-selftest-\(getpid())")
    try? fm.removeItem(at: tempDir)
    do {
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    } catch {
        writeStderr("selftest failed: cannot create temp dir: \(error)\n")
        Darwin.exit(1)
    }
    defer { try? fm.removeItem(at: tempDir) }

    let testBox = SelfTestBox(root: tempDir.path)
    let boxPtr = Unmanaged.passRetained(testBox).toOpaque()
    var context = FSEventStreamContext(version: 0, info: boxPtr, retain: nil, release: nil, copyDescription: nil)

    let callback: FSEventStreamCallback = { _, info, numEvents, eventPathsPtr, eventFlags, _ in
        guard let info else { return }
        let box = Unmanaged<SelfTestBox>.fromOpaque(info).takeUnretainedValue()
        let paths = Unmanaged<CFArray>.fromOpaque(eventPathsPtr).takeUnretainedValue() as NSArray
        for i in 0..<numEvents {
            guard let path = paths[i] as? String else { continue }
            let out = mapFSEventLines(path: path, flags: eventFlags[i], state: box.state)
            if !out.isEmpty {
                box.append(out)
            }
        }
    }

    let createFlags = FSEventStreamCreateFlags(
        kFSEventStreamCreateFlagFileEvents |
        kFSEventStreamCreateFlagNoDefer |
        kFSEventStreamCreateFlagUseCFTypes
    )
    let resolvedRoot = tempDir.resolvingSymlinksInPath().path
    guard let stream = FSEventStreamCreate(
        kCFAllocatorDefault,
        callback,
        &context,
        [resolvedRoot] as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        0.01,
        createFlags
    ) else {
        writeStderr("selftest failed: FSEventStreamCreate\n")
        Darwin.exit(1)
    }

    let queue = DispatchQueue(label: "umbilical.selftest")
    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
        writeStderr("selftest failed: FSEventStreamStart\n")
        Darwin.exit(1)
    }

    let fileA = tempDir.appendingPathComponent("hello.luau")
    let fileB = tempDir.appendingPathComponent("renamed.luau")
    try? Data("return 1\n".utf8).write(to: fileA)
    try? fm.moveItem(at: fileA, to: fileB)
    try? fm.removeItem(at: fileB)

    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline && testBox.count() == 0 {
        Thread.sleep(forTimeInterval: 0.02)
    }

    queue.sync {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
    Unmanaged<SelfTestBox>.fromOpaque(boxPtr).release()

    let captured = testBox.snapshot()
    if captured.isEmpty {
        writeStderr("selftest failed: no FSEvents received\n")
        Darwin.exit(1)
    }
    writeStdout("SELFTEST OK (\(captured.count) event(s))\n")
    Darwin.exit(0)
}

// MARK: - realpath

/// Reads paths from stdin, one per line, and prints each one's canonical path (realpath(3): every symbolic link
/// resolved, as FSEvents reports it), or an empty line for a path that does not exist. Serve maps events from a
/// linked folder's target back to the path the project uses (src/lib/watcher.luau).
private func runRealpath() -> Never {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let text = String(decoding: data, as: UTF8.self)
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" {
        lines.removeLast()  // the newline after the last path
    }
    var output = ""
    for raw in lines {
        let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        if !line.isEmpty, let resolved = Darwin.realpath(line, nil) {
            output += String(cString: resolved)
            free(resolved)
        }
        output += "\n"
    }
    writeStdout(output)
    Darwin.exit(0)
}

// MARK: - main

let rawArgs = Array(CommandLine.arguments.dropFirst())
guard let cmd = rawArgs.first else {
    writeStderr("usage: umbilical-native <watch|studio|open|tray|realpath|selftest> ...\n")
    Darwin.exit(1)
}

let rest = Array(rawArgs.dropFirst())
switch cmd {
case "watch":
    runWatch(rest)
case "studio":
    runStudio(rest)
case "open":
    runOpen(rest)
case "tray":
    MainActor.assumeIsolated { runTray(rest) }
case "realpath":
    runRealpath()
case "selftest":
    runSelfTest()
default:
    writeStderr("unknown command: \(cmd)\n")
    Darwin.exit(1)
}
