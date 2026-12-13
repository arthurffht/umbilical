// `umbilical-native tray <name> [--test]`: the status item in the menu bar (docs/engineering/phase5.md, item 8).
//
// Reads one JSON object per line on stdin (the state of `serve` or of a `--watch` command), prints one line per menu
// choice on stdout, and exits, removing its item, when stdin closes. `--test` shows no UI: it echoes every applied
// state as `applied|<state>|<tooltip>` and takes menu clicks from stdin as `click|<choice>`. The state handling is
// mirrored in native/windows/tray.zig.

import AppKit
import CoreGraphics
import Darwin
import Foundation
import UserNotifications

/// The states `serve` sends (waiting, syncing, synced, error) and the ones the `--watch` commands add (building, ok).
private enum TrayKind: String, Sendable {
    case waiting, syncing, synced, error, building, ok
}

private let trayChoices = ["open-folder", "open-editor", "copy-port", "stop"]

private let tooltipUnits = 127
private let titleUnits = 63
private let bodyUnits = 255

private struct TrayNotification: Sendable {
    let title: String
    let body: String
}

private struct TrayState: Sendable {
    let kind: TrayKind
    /// Nil for the `--watch` commands, which have no server.
    let port: Int?
    let watching: Bool
    let tooltip: String
    let notification: TrayNotification?
}

private func jsonInteger(_ object: [String: Any], _ key: String) -> Int? {
    guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    let value = number.doubleValue
    guard value.isFinite, abs(value) <= 1e15 else { return nil }
    return Int(value)
}

/// The first line of `text`, with control characters replaced by spaces.
private func firstLine(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
    var out = String.UnicodeScalarView()
    for scalar in trimmed.unicodeScalars {
        if scalar == "\n" || scalar == "\r" {
            break
        }
        out.append(scalar.value < 0x20 || scalar.value == 0x7F ? " " : scalar)
    }
    return String(out)
}

/// `text` cut to at most `limit` UTF-16 units (as on Windows), with an ellipsis when something was cut.
private func truncate(_ text: String, _ limit: Int) -> String {
    if text.utf16.count <= limit {
        return text
    }
    var units = 0
    var out = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        units += scalar.value > 0xFFFF ? 2 : 1
        if units > limit - 1 {
            break
        }
        out.append(scalar)
    }
    return String(out) + "\u{2026}"
}

/// Parses one state line. `name` is used when the line names no project.
private func parseState(_ line: String, name: String) -> TrayState? {
    guard let value = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
          let object = value as? [String: Any],
          let kind = (object["state"] as? String).flatMap(TrayKind.init(rawValue:))
    else {
        return nil
    }
    let project = firstLine(object["project"] as? String ?? name)
    let command = object["command"] as? String
    let port = jsonInteger(object, "port").flatMap { $0 > 0 && $0 <= 65535 ? $0 : nil }
    let clients = jsonInteger(object, "clients") ?? 0
    let message = firstLine(object["error"] as? String ?? "")

    // "Umbilical: Subframe, port 34873, 1 Studio connected, in sync (r42)"
    var parts = "Umbilical: \(project)"
    if let command {
        parts += ", \(firstLine(command))"
    }
    if let port {
        parts += ", port \(port)"
    }
    if clients > 0 && kind != .waiting {
        parts += ", \(clients) \(clients == 1 ? "Studio" : "Studios") connected"
    }
    let status: String
    switch kind {
    case .waiting: status = "waiting for Studio"
    case .syncing: status = "syncing"
    case .synced: status = "in sync"
    case .error: status = "error"
    case .building: status = "building"
    case .ok: status = "up to date"
    }
    parts += ", \(status)"
    if let revision = jsonInteger(object, "revision") {
        parts += " (r\(revision))"
    }
    if kind == .error && !message.isEmpty {
        parts += ": \(message)"
    }

    var notification: TrayNotification?
    let title = truncate("Umbilical: \(project)", titleUnits)
    switch object["notify"] as? String {
    case "broken":
        let body = message.isEmpty ? "The project has an error." : "The project has an error: \(message)"
        notification = TrayNotification(title: title, body: truncate(body, bodyUnits))
    case "fixed":
        notification = TrayNotification(title: title, body: "The project builds again.")
    default:
        break
    }

    return TrayState(
        kind: kind,
        port: port,
        watching: command != nil,
        tooltip: truncate(parts, tooltipUnits),
        notification: notification
    )
}

/// Calls `onLine` for every line of stdin until it closes. Lines over 64 KiB are dropped.
private func readStdinLines(_ onLine: (String) -> Void) {
    var line: [UInt8] = []
    var dropping = false
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
        if count < 0 && Darwin.errno == EINTR {
            continue
        }
        if count <= 0 {
            break
        }
        for byte in chunk[0..<count] {
            if byte == 10 {
                if line.last == 13 {
                    line.removeLast()
                }
                if !dropping && !line.isEmpty {
                    onLine(String(decoding: line, as: UTF8.self))
                }
                line.removeAll(keepingCapacity: true)
                dropping = false
            } else if line.count < 64 * 1024 {
                line.append(byte)
            } else {
                dropping = true
            }
        }
    }
}

// MARK: test mode

private func runTrayTest(_ name: String) -> Never {
    writeStdout("ready\n")
    var port: Int?
    readStdinLines { line in
        if line.hasPrefix("click|") {
            let choice = String(line.dropFirst("click|".count))
            if !trayChoices.contains(choice) {
                writeStderr("tray: unknown menu choice\n")
            } else if choice == "copy-port" && port == nil {
                // The menu offers "Copy port" only when there is a port.
                writeStderr("tray: no port to copy\n")
            } else {
                writeStdout("\(choice)\n")
            }
            return
        }
        guard let state = parseState(line, name: name) else {
            writeStderr("tray: ignored a line that is not a state\n")
            return
        }
        port = state.port
        writeStdout("applied|\(state.kind.rawValue)|\(state.tooltip)\n")
        if let notification = state.notification {
            writeStdout("notify|\(notification.title)|\(notification.body)\n")
        }
    }
    Darwin.exit(0)
}

// MARK: menu bar

/// The menu bar template image (assets/tray.svg, in the bundle's resources, 18 points at 1x and 2x).
private func loadTemplate() -> NSImage? {
    guard let resources = Bundle.main.resourceURL else { return nil }
    let size = NSSize(width: 18, height: 18)
    let image = NSImage(size: size)
    for file in ["tray-template.png", "tray-template@2x.png"] {
        guard let data = try? Data(contentsOf: resources.appendingPathComponent(file)),
              let representation = NSBitmapImageRep(data: data)
        else {
            continue
        }
        representation.size = size
        image.addRepresentation(representation)
    }
    if image.representations.isEmpty {
        return nil
    }
    image.isTemplate = true
    return image
}

/// The image of a state: the template itself, which the system recolours for light and dark menu bars, or the glyph
/// in the menu bar's text colour with a coloured mark (a template image would recolour the mark too).
private func statusImage(_ kind: TrayKind, template: NSImage) -> NSImage {
    let color: NSColor
    switch kind {
    case .synced, .ok: return template
    case .syncing, .building: color = .systemBlue
    case .waiting: color = .systemOrange
    case .error: color = .systemRed
    }
    // The handler runs whenever the item is drawn, under the menu bar's appearance, so the colours follow it.
    let image = NSImage(size: template.size, flipped: false) { rect in
        guard let context = NSGraphicsContext.current else { return false }
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        template.draw(in: rect)
        NSColor.labelColor.set()
        rect.fill(using: .sourceAtop)
        // The same mark as the Windows icons (scripts/icons.luau): in the 48 unit view box of tray.svg, centred at
        // (37.5, 37.5) from the top left, with radius 9.5 in a gap of radius 12.
        let unit = rect.width / 48
        func circle(_ radius: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: NSRect(
                x: rect.minX + (37.5 - radius) * unit,
                y: rect.minY + (48 - 37.5 - radius) * unit,
                width: 2 * radius * unit,
                height: 2 * radius * unit
            ))
        }
        context.compositingOperation = .destinationOut
        NSColor.black.setFill()
        circle(12).fill()
        context.compositingOperation = .sourceOver
        color.setFill()
        circle(9.5).fill()
        context.cgContext.endTransparencyLayer()
        return true
    }
    image.isTemplate = false
    return image
}

private func postNotification(_ notification: TrayNotification) {
    // The notification center needs a bundle; the helper runs from Umbilical-<hash>.app (src/lib/native.luau).
    guard Bundle.main.bundleIdentifier != nil else { return }
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
        guard granted else {
            writeStderr("tray: notifications are not allowed \(error?.localizedDescription ?? "")\n")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }
}

@MainActor
private final class TrayController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let template: NSImage
    private let name: String
    private let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let copyItem = NSMenuItem(title: "Copy port", action: nil, keyEquivalent: "")
    private let stopItem = NSMenuItem(title: "Stop server", action: nil, keyEquivalent: "")
    private var port: Int?

    init(name: String, template: NSImage) {
        self.name = name
        self.template = template
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        header.title = "Umbilical: \(name)"
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        let openFolder = NSMenuItem(title: "Open project folder", action: #selector(openFolderClicked), keyEquivalent: "")
        let openEditor = NSMenuItem(title: "Open in editor", action: #selector(openEditorClicked), keyEquivalent: "")
        copyItem.action = #selector(copyPortClicked)
        copyItem.isHidden = true
        stopItem.action = #selector(stopClicked)
        for entry in [openFolder, openEditor, copyItem] {
            entry.target = self
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        stopItem.target = self
        menu.addItem(stopItem)
        item.menu = menu
        item.button?.image = template
        item.button?.toolTip = header.title
    }

    var shown: Bool {
        item.button != nil
    }

    func apply(line: String) {
        guard let state = parseState(line, name: name) else {
            writeStderr("tray: ignored a line that is not a state\n")
            return
        }
        port = state.port
        header.title = state.tooltip
        item.button?.toolTip = state.tooltip
        item.button?.image = statusImage(state.kind, template: template)
        copyItem.isHidden = state.port == nil
        if let port = state.port {
            copyItem.title = "Copy port (\(port))"
        }
        stopItem.title = state.watching ? "Stop watching" : "Stop server"
        if let notification = state.notification {
            postNotification(notification)
        }
    }

    func remove() {
        NSStatusBar.system.removeStatusItem(item)
    }

    @objc private func openFolderClicked() {
        writeStdout("open-folder\n")
    }

    @objc private func openEditorClicked() {
        writeStdout("open-editor\n")
    }

    @objc private func copyPortClicked() {
        guard let port else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(port), forType: .string)
        writeStdout("copy-port\n")
    }

    @objc private func stopClicked() {
        writeStdout("stop\n")
    }
}

/// Why there is no menu bar to show an item in, or nil.
private func unavailableReason() -> String? {
    let environment = ProcessInfo.processInfo.environment
    for key in ["SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY"] where !(environment[key] ?? "").isEmpty {
        return "SSH session"
    }
    if CGSessionCopyCurrentDictionary() == nil {
        return "no graphical session"
    }
    return nil
}

private func unavailable(_ reason: String) -> Never {
    writeStdout("unavailable|\(reason)\n")
    Darwin.exit(0)
}

@MainActor
private func runTrayIcon(_ name: String) -> Never {
    if let reason = unavailableReason() {
        unavailable(reason)
    }
    guard let template = loadTemplate() else {
        unavailable("the status artwork is missing from the app bundle")
    }
    let application = NSApplication.shared
    // A menu bar item only: no Dock icon, no main menu.
    application.setActivationPolicy(.accessory)
    if NSScreen.screens.isEmpty {
        unavailable("no screen")
    }
    let controller = TrayController(name: name, template: template)
    if !controller.shown {
        unavailable("the menu bar did not accept the item")
    }
    writeStdout("ready\n")
    DispatchQueue.global(qos: .utility).async {
        readStdinLines { line in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { controller.apply(line: line) }
            }
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                controller.remove()
                Darwin.exit(0)
            }
        }
    }
    application.run()
    Darwin.exit(0)
}

@MainActor
func runTray(_ args: [String]) -> Never {
    guard let name = args.first else {
        writeStderr("usage: umbilical-native tray <name> [--test]\n")
        Darwin.exit(1)
    }
    var testing = false
    for option in args.dropFirst() {
        if option == "--test" {
            testing = true
        } else {
            writeStderr("error: unknown tray option \(option)\n")
            Darwin.exit(1)
        }
    }
    if testing {
        runTrayTest(name)
    }
    runTrayIcon(name)
}
