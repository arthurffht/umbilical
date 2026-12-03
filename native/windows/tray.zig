//! `umbilical-native tray <name> [--test]`: the status icon in the notification area (docs/phase5.md, item 8).
//!
//! Reads one JSON object per line on stdin (the state of `serve` or of a `--watch` command), prints one line per menu
//! choice on stdout, and exits, removing its icon, when stdin closes. `--test` shows no UI: it echoes every applied
//! state as `applied|<state>|<tooltip>` and takes menu clicks from stdin as `click|<choice>`. The state handling is
//! mirrored in native/macos/main.swift.

const std = @import("std");
const main = @import("main.zig");

const BOOL = main.BOOL;
const DWORD = main.DWORD;
const UINT = main.UINT;
const INT = main.INT;
const LONG = main.LONG;
const WORD = main.WORD;
const HANDLE = main.HANDLE;
const HWND = main.HWND;
const LPCWSTR = main.LPCWSTR;
const writeStdout = main.writeStdout;
const writeStderr = main.writeStderr;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const HMENU = *anyopaque;
const HICON = *anyopaque;
const WPARAM = usize;
const LPARAM = isize;
const LRESULT = isize;
const WNDPROC = *const fn (HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
const RESID = ?*align(1) const anyopaque;

const WNDCLASSEXW = extern struct {
    cbSize: UINT = @sizeOf(WNDCLASSEXW),
    style: UINT = 0,
    lpfnWndProc: WNDPROC,
    cbClsExtra: INT = 0,
    cbWndExtra: INT = 0,
    hInstance: ?HANDLE = null,
    hIcon: ?HICON = null,
    hCursor: ?HANDLE = null,
    hbrBackground: ?HANDLE = null,
    lpszMenuName: ?LPCWSTR = null,
    lpszClassName: LPCWSTR,
    hIconSm: ?HICON = null,
};

const POINT = extern struct { x: LONG = 0, y: LONG = 0 };

const MSG = extern struct {
    hwnd: ?HWND = null,
    message: UINT = 0,
    wParam: WPARAM = 0,
    lParam: LPARAM = 0,
    time: DWORD = 0,
    pt: POINT = .{},
    lPrivate: DWORD = 0,
};

const GUID = extern struct { data1: u32 = 0, data2: u16 = 0, data3: u16 = 0, data4: [8]u8 = @splat(0) };

const NOTIFYICONDATAW = extern struct {
    cbSize: DWORD = @sizeOf(NOTIFYICONDATAW),
    hWnd: ?HWND = null,
    uID: UINT = 0,
    uFlags: UINT = 0,
    uCallbackMessage: UINT = 0,
    hIcon: ?HICON = null,
    szTip: [128]u16 = @splat(0),
    dwState: DWORD = 0,
    dwStateMask: DWORD = 0,
    szInfo: [256]u16 = @splat(0),
    uVersion: UINT = 0,
    szInfoTitle: [64]u16 = @splat(0),
    dwInfoFlags: DWORD = 0,
    guidItem: GUID = .{},
    hBalloonIcon: ?HICON = null,
};

comptime {
    if (@sizeOf(NOTIFYICONDATAW) != 976) @compileError("NOTIFYICONDATAW does not have its x64 layout");
}

const USEROBJECTFLAGS = extern struct { fInherit: BOOL = 0, fReserved: BOOL = 0, dwFlags: DWORD = 0 };

const WM_NULL: UINT = 0x0000;
const WM_DESTROY: UINT = 0x0002;
const WM_CLOSE: UINT = 0x0010;
const WM_QUERYENDSESSION: UINT = 0x0011;
const WM_ENDSESSION: UINT = 0x0016;
const WM_SETTINGCHANGE: UINT = 0x001A;
const WM_CONTEXTMENU: UINT = 0x007B;
const WM_DISPLAYCHANGE: UINT = 0x007E;
const NIN_SELECT: UINT = 0x0400;
const NIN_KEYSELECT: UINT = 0x0401;
const WM_APP_ICON: UINT = 0x8001;
const WM_APP_LINE: UINT = 0x8002;
const WM_APP_EOF: UINT = 0x8003;

const WS_POPUP: DWORD = 0x80000000;
const WS_EX_TOOLWINDOW: DWORD = 0x00000080;

const NIM_ADD: DWORD = 0;
const NIM_MODIFY: DWORD = 1;
const NIM_DELETE: DWORD = 2;
const NIM_SETVERSION: DWORD = 4;
const NIF_MESSAGE: UINT = 0x01;
const NIF_ICON: UINT = 0x02;
const NIF_TIP: UINT = 0x04;
const NIF_INFO: UINT = 0x10;
const NIF_SHOWTIP: UINT = 0x80;
const NOTIFYICON_VERSION_4: UINT = 4;
const NIIF_USER: DWORD = 0x04;
const NIIF_LARGE_ICON: DWORD = 0x20;
const ICON_UID: UINT = 1;

const MF_STRING: UINT = 0x0000;
const MF_SEPARATOR: UINT = 0x0800;
const TPM_RIGHTBUTTON: UINT = 0x0002;
const TPM_BOTTOMALIGN: UINT = 0x0020;
const TPM_NONOTIFY: UINT = 0x0080;
const TPM_RETURNCMD: UINT = 0x0100;

const SM_CXSMICON: INT = 49;
const CF_UNICODETEXT: UINT = 13;
const GMEM_MOVEABLE: UINT = 0x0002;
const RT_RCDATA: usize = 10;
const HKEY_CURRENT_USER: usize = 0xFFFFFFFF80000001;
const RRF_RT_REG_DWORD: DWORD = 0x00000010;
const UOI_FLAGS: INT = 1;
const WSF_VISIBLE: DWORD = 0x0001;
const CTRL_C_EVENT: DWORD = 0;
const CTRL_BREAK_EVENT: DWORD = 1;
const SMTO_ABORTIFHUNG: UINT = 0x0002;

extern "kernel32" fn GetModuleHandleW(lpModuleName: ?LPCWSTR) callconv(.winapi) ?HANDLE;
extern "kernel32" fn FindResourceW(hModule: ?HANDLE, lpName: RESID, lpType: RESID) callconv(.winapi) ?HANDLE;
extern "kernel32" fn LoadResource(hModule: ?HANDLE, hResInfo: HANDLE) callconv(.winapi) ?HANDLE;
extern "kernel32" fn LockResource(hResData: HANDLE) callconv(.winapi) ?[*]u8;
extern "kernel32" fn SizeofResource(hModule: ?HANDLE, hResInfo: HANDLE) callconv(.winapi) DWORD;
extern "kernel32" fn SetConsoleCtrlHandler(handler: *const fn (DWORD) callconv(.winapi) BOOL, add: BOOL) callconv(.winapi) BOOL;
extern "kernel32" fn SetUnhandledExceptionFilter(filter: *const fn (?*anyopaque) callconv(.winapi) LONG) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn ProcessIdToSessionId(dwProcessId: DWORD, pSessionId: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) DWORD;
extern "kernel32" fn GlobalAlloc(uFlags: UINT, dwBytes: usize) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GlobalLock(hMem: HANDLE) callconv(.winapi) ?[*]u8;
extern "kernel32" fn GlobalUnlock(hMem: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn GlobalFree(hMem: HANDLE) callconv(.winapi) ?HANDLE;
extern "kernel32" fn Sleep(dwMilliseconds: DWORD) callconv(.winapi) void;

extern "user32" fn RegisterClassExW(lpwcx: *const WNDCLASSEXW) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(dwExStyle: DWORD, lpClassName: LPCWSTR, lpWindowName: LPCWSTR, dwStyle: DWORD, x: INT, y: INT, nWidth: INT, nHeight: INT, hWndParent: ?HWND, hMenu: ?HMENU, hInstance: ?HANDLE, lpParam: ?*anyopaque) callconv(.winapi) ?HWND;
extern "user32" fn DefWindowProcW(hWnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn DestroyWindow(hWnd: HWND) callconv(.winapi) BOOL;
extern "user32" fn GetMessageW(lpMsg: *MSG, hWnd: ?HWND, wMsgFilterMin: UINT, wMsgFilterMax: UINT) callconv(.winapi) BOOL;
extern "user32" fn TranslateMessage(lpMsg: *const MSG) callconv(.winapi) BOOL;
extern "user32" fn DispatchMessageW(lpMsg: *const MSG) callconv(.winapi) LRESULT;
extern "user32" fn PostQuitMessage(nExitCode: INT) callconv(.winapi) void;
extern "user32" fn PostMessageW(hWnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) BOOL;
extern "user32" fn SendMessageW(hWnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn SendMessageTimeoutW(hWnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM, flags: UINT, timeout: UINT, result: ?*usize) callconv(.winapi) LRESULT;
extern "user32" fn RegisterWindowMessageW(lpString: LPCWSTR) callconv(.winapi) UINT;
extern "user32" fn FindWindowW(lpClassName: ?LPCWSTR, lpWindowName: ?LPCWSTR) callconv(.winapi) ?HWND;
extern "user32" fn SetForegroundWindow(hWnd: HWND) callconv(.winapi) BOOL;
extern "user32" fn CreatePopupMenu() callconv(.winapi) ?HMENU;
extern "user32" fn AppendMenuW(hMenu: HMENU, uFlags: UINT, uIDNewItem: usize, lpNewItem: ?LPCWSTR) callconv(.winapi) BOOL;
extern "user32" fn TrackPopupMenu(hMenu: HMENU, uFlags: UINT, x: INT, y: INT, nReserved: INT, hWnd: HWND, prcRect: ?*const anyopaque) callconv(.winapi) INT;
extern "user32" fn EndMenu() callconv(.winapi) BOOL;
extern "user32" fn DestroyMenu(hMenu: HMENU) callconv(.winapi) BOOL;
extern "user32" fn GetSystemMetrics(nIndex: INT) callconv(.winapi) INT;
extern "user32" fn SetProcessDPIAware() callconv(.winapi) BOOL;
extern "user32" fn CreateIconFromResourceEx(presbits: [*]u8, dwResSize: DWORD, fIcon: BOOL, dwVer: DWORD, cxDesired: INT, cyDesired: INT, flags: UINT) callconv(.winapi) ?HICON;
extern "user32" fn DestroyIcon(hIcon: HICON) callconv(.winapi) BOOL;
extern "user32" fn LoadIconW(hInstance: ?HANDLE, lpIconName: RESID) callconv(.winapi) ?HICON;
extern "user32" fn GetProcessWindowStation() callconv(.winapi) ?HANDLE;
extern "user32" fn GetUserObjectInformationW(hObj: HANDLE, nIndex: INT, pvInfo: *anyopaque, nLength: DWORD, lpnLengthNeeded: ?*DWORD) callconv(.winapi) BOOL;
extern "user32" fn OpenClipboard(hWndNewOwner: ?HWND) callconv(.winapi) BOOL;
extern "user32" fn EmptyClipboard() callconv(.winapi) BOOL;
extern "user32" fn SetClipboardData(uFormat: UINT, hMem: HANDLE) callconv(.winapi) ?HANDLE;
extern "user32" fn CloseClipboard() callconv(.winapi) BOOL;

extern "shell32" fn Shell_NotifyIconW(dwMessage: DWORD, lpData: *NOTIFYICONDATAW) callconv(.winapi) BOOL;
extern "advapi32" fn RegGetValueW(hkey: usize, lpSubKey: LPCWSTR, lpValue: LPCWSTR, dwFlags: DWORD, pdwType: ?*DWORD, pvData: ?*anyopaque, pcbData: ?*DWORD) callconv(.winapi) LONG;

// ---- state ----------------------------------------------------------------

/// The states `serve` sends (waiting, syncing, synced, error) and the ones the `--watch` commands add (building, ok).
const Kind = enum { waiting, syncing, synced, @"error", building, ok };

const Choice = enum { @"open-folder", @"open-editor", @"copy-port", stop };

const TIP_UNITS = 127;
const TITLE_UNITS = 63;
const BODY_UNITS = 255;

const Notification = struct { title: []const u8, body: []const u8 };

const State = struct {
    kind: Kind,
    /// Null for the `--watch` commands, which have no server.
    port: ?u16,
    watching: bool,
    tooltip: []const u8,
    notification: ?Notification,
};

fn jsonString(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn jsonInteger(object: std.json.ObjectMap, key: []const u8) ?i64 {
    const value = object.get(key) orelse return null;
    return switch (value) {
        .integer => |i| i,
        .float => |f| if (f >= -1e15 and f <= 1e15) @as(i64, @intFromFloat(f)) else null,
        else => null,
    };
}

/// The first line of `text`, with control characters replaced by spaces.
fn firstLine(alloc: std.mem.Allocator, text: []const u8) ![]const u8 {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    const end = std.mem.findAny(u8, trimmed, "\r\n") orelse trimmed.len;
    const line = try alloc.dupe(u8, trimmed[0..end]);
    for (line) |*c| {
        if (c.* < 0x20 or c.* == 0x7F) c.* = ' ';
    }
    return line;
}

/// `text` cut to at most `limit` UTF-16 units, with an ellipsis when something was cut.
fn truncate(alloc: std.mem.Allocator, text: []const u8, limit: usize) ![]const u8 {
    var units: usize = 0;
    var index: usize = 0;
    var keep: usize = 0;
    while (index < text.len) {
        const length: usize = std.unicode.utf8ByteSequenceLength(text[index]) catch 1;
        units += if (length == 4) 2 else 1;
        index = @min(index + length, text.len);
        if (units <= limit - 1) keep = index;
        if (units > limit) return std.mem.concat(alloc, u8, &.{ text[0..keep], "\u{2026}" });
    }
    return text;
}

/// Parses one state line. `name` is used when the line names no project.
fn parseState(alloc: std.mem.Allocator, line: []const u8, name: []const u8) !State {
    const value = try std.json.parseFromSliceLeaky(std.json.Value, alloc, line, .{});
    const object = switch (value) {
        .object => |o| o,
        else => return error.NotAnObject,
    };
    const kind = std.meta.stringToEnum(Kind, jsonString(object, "state") orelse return error.NoState) orelse
        return error.UnknownState;
    const project = try firstLine(alloc, jsonString(object, "project") orelse name);
    const command = jsonString(object, "command");
    const port: ?u16 = if (jsonInteger(object, "port")) |p|
        (if (p > 0 and p <= 65535) @as(u16, @intCast(p)) else null)
    else
        null;
    const clients = jsonInteger(object, "clients") orelse 0;
    const message = try firstLine(alloc, jsonString(object, "error") orelse "");

    // "Umbilical: Subframe, port 34873, 1 Studio connected, in sync (r42)"
    var parts: std.ArrayList(u8) = .empty;
    try parts.appendSlice(alloc, try std.fmt.allocPrint(alloc, "Umbilical: {s}", .{project}));
    if (command) |c| try parts.appendSlice(alloc, try std.fmt.allocPrint(alloc, ", {s}", .{try firstLine(alloc, c)}));
    if (port) |p| try parts.appendSlice(alloc, try std.fmt.allocPrint(alloc, ", port {d}", .{p}));
    if (clients > 0 and kind != .waiting) {
        const noun: []const u8 = if (clients == 1) "Studio" else "Studios";
        try parts.appendSlice(alloc, try std.fmt.allocPrint(alloc, ", {d} {s} connected", .{ clients, noun }));
    }
    const status: []const u8 = switch (kind) {
        .waiting => "waiting for Studio",
        .syncing => "syncing",
        .synced => "in sync",
        .@"error" => "error",
        .building => "building",
        .ok => "up to date",
    };
    try parts.appendSlice(alloc, try std.fmt.allocPrint(alloc, ", {s}", .{status}));
    if (jsonInteger(object, "revision")) |r| {
        try parts.appendSlice(alloc, try std.fmt.allocPrint(alloc, " (r{d})", .{r}));
    }
    if (kind == .@"error" and message.len > 0) {
        try parts.appendSlice(alloc, try std.fmt.allocPrint(alloc, ": {s}", .{message}));
    }

    var notification: ?Notification = null;
    if (jsonString(object, "notify")) |what| {
        const title = try truncate(alloc, try std.fmt.allocPrint(alloc, "Umbilical: {s}", .{project}), TITLE_UNITS);
        if (std.mem.eql(u8, what, "broken")) {
            const body = if (message.len > 0)
                try std.fmt.allocPrint(alloc, "The project has an error: {s}", .{message})
            else
                "The project has an error.";
            notification = .{ .title = title, .body = try truncate(alloc, body, BODY_UNITS) };
        } else if (std.mem.eql(u8, what, "fixed")) {
            notification = .{ .title = title, .body = "The project builds again." };
        }
    }

    return .{
        .kind = kind,
        .port = port,
        .watching = command != null,
        .tooltip = try truncate(alloc, parts.items, TIP_UNITS),
        .notification = notification,
    };
}

// ---- stdin ----------------------------------------------------------------

const LINE_LIMIT = 64 * 1024;

var line_buffer: [LINE_LIMIT]u8 = undefined;

/// Calls `onLine` for every line of stdin until it closes. Lines over the limit are dropped.
fn readLines(context: anytype, comptime onLine: fn (@TypeOf(context), []const u8) void) void {
    const stdin = main.GetStdHandle(main.STD_INPUT_HANDLE);
    if (stdin == main.INVALID_HANDLE_VALUE) return;
    var length: usize = 0;
    var dropping = false;
    var chunk: [4096]u8 = undefined;
    while (true) {
        var count: DWORD = 0;
        if (main.ReadFile(stdin, &chunk, chunk.len, &count, null) == 0 or count == 0) break;
        for (chunk[0..count]) |byte| {
            if (byte == '\n') {
                if (!dropping) {
                    const line = std.mem.trimEnd(u8, line_buffer[0..length], "\r");
                    if (line.len > 0) onLine(context, line);
                }
                length = 0;
                dropping = false;
            } else if (length < line_buffer.len) {
                line_buffer[length] = byte;
                length += 1;
            } else {
                dropping = true;
            }
        }
    }
}

// ---- test mode ------------------------------------------------------------

const TestContext = struct {
    name: []const u8,
    port: ?u16 = null,
};

fn testLine(context: *TestContext, line: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    if (std.mem.startsWith(u8, line, "click|")) {
        const choice = std.meta.stringToEnum(Choice, line["click|".len..]) orelse {
            writeStderr("tray: unknown menu choice\n");
            return;
        };
        // The menu offers "Copy port" only when there is a port.
        if (choice == .@"copy-port" and context.port == null) {
            writeStderr("tray: no port to copy\n");
            return;
        }
        writeStdout(std.fmt.allocPrint(alloc, "{s}\n", .{@tagName(choice)}) catch return);
        return;
    }
    const state = parseState(alloc, line, context.name) catch {
        writeStderr("tray: ignored a line that is not a state\n");
        return;
    };
    context.port = state.port;
    writeStdout(std.fmt.allocPrint(alloc, "applied|{s}|{s}\n", .{ @tagName(state.kind), state.tooltip }) catch return);
    if (state.notification) |n| {
        writeStdout(std.fmt.allocPrint(alloc, "notify|{s}|{s}\n", .{ n.title, n.body }) catch return);
    }
}

// ---- notification area ----------------------------------------------------

const Tray = struct {
    window: ?HWND = null,
    instance: ?HANDLE = null,
    added: bool = false,
    kind: Kind = .synced,
    port: ?u16 = null,
    watching: bool = false,
    tip: [128]u16 = @splat(0),
    light: bool = false,
    icon: ?HICON = null,
    icon_key: u32 = 0,
    menu_open: bool = false,
    quitting: bool = false,
    taskbar_created: UINT = 0,
    name: []const u8 = "",
};

var tray: Tray = .{};

/// Copies UTF-8 into a fixed NUL-terminated UTF-16 field, cutting what does not fit.
fn setWide(field: []u16, text: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const wide = main.utf8ToUtf16Z(arena.allocator(), text) catch return;
    const length = @min(wide.len, field.len - 1);
    @memcpy(field[0..length], wide[0..length]);
    @memset(field[length..], 0);
}

fn lightTaskbar() bool {
    var value: DWORD = 0;
    var size: DWORD = @sizeOf(DWORD);
    const status = RegGetValueW(
        HKEY_CURRENT_USER,
        L("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
        L("SystemUsesLightTheme"),
        RRF_RT_REG_DWORD,
        null,
        &value,
        &size,
    );
    // Absent before Windows 10 1903, whose taskbar is dark.
    return status == 0 and value != 0;
}

/// Loads the icon of the current state and theme (assets/generated/tray-*.png, embedded by umbilical.rc) unless it
/// is already the one shown. Returns the icon it replaces, to destroy once the shell has the new one.
fn refreshIcon() ?HICON {
    const mark: u32 = switch (tray.kind) {
        .synced, .ok => 0,
        .syncing, .building => 1,
        .waiting => 2,
        .@"error" => 3,
    };
    const theme: u32 = if (tray.light) 0 else 1;
    const wanted: INT = @max(GetSystemMetrics(SM_CXSMICON), 16);
    const index: u32 = if (wanted <= 16) 0 else if (wanted <= 20) 1 else if (wanted <= 24) 2 else 3;
    const id: u32 = 1000 + mark * 100 + theme * 10 + index;
    const key: u32 = id * 1000 + @as(u32, @intCast(wanted));
    if (tray.icon != null and tray.icon_key == key) return null;

    const found = FindResourceW(tray.instance, @ptrFromInt(id), @ptrFromInt(RT_RCDATA)) orelse return null;
    const size = SizeofResource(tray.instance, found);
    const loaded = LoadResource(tray.instance, found) orelse return null;
    const bytes = LockResource(loaded) orelse return null;
    const icon = CreateIconFromResourceEx(bytes, size, 1, 0x00030000, wanted, wanted, 0) orelse return null;
    const previous = tray.icon;
    tray.icon = icon;
    tray.icon_key = key;
    return previous;
}

fn iconData(flags: UINT) NOTIFYICONDATAW {
    return .{
        .hWnd = tray.window,
        .uID = ICON_UID,
        .uFlags = flags,
        .uCallbackMessage = WM_APP_ICON,
        .hIcon = tray.icon,
        .szTip = tray.tip,
    };
}

fn addIcon() bool {
    var data = iconData(NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP);
    if (Shell_NotifyIconW(NIM_ADD, &data) == 0) {
        // A busy shell can time out after adding the icon.
        if (Shell_NotifyIconW(NIM_MODIFY, &data) == 0) return false;
    }
    tray.added = true;
    var version = iconData(0);
    version.uVersion = NOTIFYICON_VERSION_4;
    _ = Shell_NotifyIconW(NIM_SETVERSION, &version);
    return true;
}

fn removeIcon() void {
    if (!tray.added) return;
    tray.added = false;
    var data = iconData(0);
    _ = Shell_NotifyIconW(NIM_DELETE, &data);
}

fn showState(notification: ?Notification) void {
    const previous = refreshIcon();
    if (tray.added) {
        var data = iconData(NIF_ICON | NIF_TIP | NIF_SHOWTIP);
        if (notification) |n| {
            data.uFlags |= NIF_INFO;
            setWide(&data.szInfoTitle, n.title);
            setWide(&data.szInfo, n.body);
            data.dwInfoFlags = NIIF_USER | NIIF_LARGE_ICON;
            data.hBalloonIcon = LoadIconW(tray.instance, @ptrFromInt(1));
        }
        _ = Shell_NotifyIconW(NIM_MODIFY, &data);
    }
    if (previous) |icon| _ = DestroyIcon(icon);
}

fn applyLine(line: []const u8) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const state = parseState(arena.allocator(), line, tray.name) catch {
        writeStderr("tray: ignored a line that is not a state\n");
        return;
    };
    tray.kind = state.kind;
    tray.port = state.port;
    tray.watching = state.watching;
    setWide(&tray.tip, state.tooltip);
    showState(state.notification);
}

fn copyPort(port: u16) void {
    var digits: [8]u8 = undefined;
    const text = std.fmt.bufPrint(&digits, "{d}", .{port}) catch return;
    var attempt: u32 = 0;
    while (OpenClipboard(tray.window) == 0) : (attempt += 1) {
        if (attempt == 10) {
            writeStderr("tray: the clipboard is busy\n");
            return;
        }
        Sleep(20);
    }
    defer _ = CloseClipboard();
    _ = EmptyClipboard();
    const memory = GlobalAlloc(GMEM_MOVEABLE, (text.len + 1) * 2) orelse return;
    const bytes = GlobalLock(memory) orelse {
        _ = GlobalFree(memory);
        return;
    };
    for (text, 0..) |c, i| {
        bytes[i * 2] = c;
        bytes[i * 2 + 1] = 0;
    }
    bytes[text.len * 2] = 0;
    bytes[text.len * 2 + 1] = 0;
    _ = GlobalUnlock(memory);
    // The clipboard owns the memory once it accepts it.
    if (SetClipboardData(CF_UNICODETEXT, memory) == null) _ = GlobalFree(memory);
}

fn appendItem(menu: HMENU, choice: Choice, label: []const u8) void {
    var wide: [64]u16 = @splat(0);
    setWide(&wide, label);
    _ = AppendMenuW(menu, MF_STRING, @as(usize, @intFromEnum(choice)) + 1, @ptrCast(&wide));
}

fn showMenu(x: INT, y: INT) void {
    if (tray.menu_open) return;
    const window = tray.window orelse return;
    const menu = CreatePopupMenu() orelse return;
    defer _ = DestroyMenu(menu);
    appendItem(menu, .@"open-folder", "Open project folder");
    appendItem(menu, .@"open-editor", "Open in editor");
    const port = tray.port;
    if (port) |p| {
        var label: [32]u8 = undefined;
        appendItem(menu, .@"copy-port", std.fmt.bufPrint(&label, "Copy port ({d})", .{p}) catch "Copy port");
    }
    _ = AppendMenuW(menu, MF_SEPARATOR, 0, null);
    appendItem(menu, .stop, if (tray.watching) "Stop watching" else "Stop server");

    // Without the foreground window the menu would not close when the user clicks elsewhere.
    _ = SetForegroundWindow(window);
    tray.menu_open = true;
    const picked = TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_NONOTIFY | TPM_RETURNCMD, x, y, 0, window, null);
    tray.menu_open = false;
    _ = PostMessageW(window, WM_NULL, 0, 0);
    if (tray.quitting or picked <= 0) return;
    const choice: Choice = @enumFromInt(@as(u2, @intCast(picked - 1)));
    if (choice == .@"copy-port") {
        copyPort(port orelse return);
    }
    var out: [32]u8 = undefined;
    writeStdout(std.fmt.bufPrint(&out, "{s}\n", .{@tagName(choice)}) catch return);
}

/// Removes the icon and ends the message loop.
fn quit() void {
    tray.quitting = true;
    if (tray.menu_open) _ = EndMenu();
    removeIcon();
    PostQuitMessage(0);
}

fn windowProc(window: HWND, message: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) LRESULT {
    switch (message) {
        WM_APP_ICON => {
            const event: UINT = @intCast(@as(usize, @bitCast(lParam)) & 0xFFFF);
            if (event == WM_CONTEXTMENU or event == NIN_SELECT or event == NIN_KEYSELECT) {
                // Version 4 passes the anchor point, as two signed 16-bit coordinates.
                const x: i16 = @bitCast(@as(u16, @truncate(wParam)));
                const y: i16 = @bitCast(@as(u16, @truncate(wParam >> 16)));
                showMenu(x, y);
            }
            return 0;
        },
        WM_APP_LINE => {
            const pointer: [*]const u8 = @ptrFromInt(@as(usize, @bitCast(lParam)));
            if (!tray.quitting) applyLine(pointer[0..wParam]);
            return 0;
        },
        WM_APP_EOF, WM_CLOSE => {
            quit();
            return 0;
        },
        WM_QUERYENDSESSION => return 1,
        WM_ENDSESSION => {
            if (wParam != 0) removeIcon();
            return 0;
        },
        WM_SETTINGCHANGE, WM_DISPLAYCHANGE => {
            tray.light = lightTaskbar();
            showState(null);
            return 0;
        },
        WM_DESTROY => {
            removeIcon();
            return 0;
        },
        else => {
            // Explorer restarted: its notification area is empty again.
            if (message == tray.taskbar_created and message != 0 and !tray.quitting) {
                tray.added = false;
                _ = addIcon();
                return 0;
            }
            return DefWindowProcW(window, message, wParam, lParam);
        },
    }
}

fn consoleHandler(event: DWORD) callconv(.winapi) BOOL {
    const window = tray.window orelse return 0;
    // Ctrl+C reaches this process too: leave through the message loop, which removes the icon. When the console
    // closes the process is ended as soon as this returns, so wait for the removal.
    if (event == CTRL_C_EVENT or event == CTRL_BREAK_EVENT) {
        _ = PostMessageW(window, WM_CLOSE, 0, 0);
    } else {
        _ = SendMessageTimeoutW(window, WM_CLOSE, 0, 0, SMTO_ABORTIFHUNG, 3000, null);
    }
    return 1;
}

fn crashFilter(_: ?*anyopaque) callconv(.winapi) LONG {
    removeIcon();
    return 0; // EXCEPTION_CONTINUE_SEARCH
}

fn stdinThread(_: ?*anyopaque) callconv(.winapi) DWORD {
    const window = tray.window.?;
    const Sender = struct {
        fn send(target: HWND, line: []const u8) void {
            // Synchronous, so the line buffer can be reused as soon as it returns.
            _ = SendMessageW(target, WM_APP_LINE, line.len, @bitCast(@intFromPtr(line.ptr)));
        }
    };
    readLines(window, Sender.send);
    _ = SendMessageW(window, WM_APP_EOF, 0, 0);
    return 0;
}

fn environmentSet(name: LPCWSTR) bool {
    return main.GetEnvironmentVariableW(name, null, 0) > 1;
}

/// Why there is no notification area to show an icon in, or null.
fn unavailableReason() ?[]const u8 {
    if (environmentSet(L("SSH_CONNECTION")) or environmentSet(L("SSH_CLIENT")) or environmentSet(L("SSH_TTY"))) {
        return "SSH session";
    }
    var session: DWORD = 0;
    if (ProcessIdToSessionId(GetCurrentProcessId(), &session) != 0 and session == 0) {
        return "service session (session 0)";
    }
    if (GetProcessWindowStation()) |station| {
        var flags: USEROBJECTFLAGS = .{};
        if (GetUserObjectInformationW(station, UOI_FLAGS, &flags, @sizeOf(USEROBJECTFLAGS), null) != 0 and
            flags.dwFlags & WSF_VISIBLE == 0)
        {
            return "no visible desktop";
        }
    }
    if (FindWindowW(L("Shell_TrayWnd"), null) == null) return "no taskbar";
    return null;
}

fn unavailable(reason: []const u8) u8 {
    var out: [160]u8 = undefined;
    writeStdout(std.fmt.bufPrint(&out, "unavailable|{s}\n", .{reason}) catch "unavailable|unknown\n");
    return 0;
}

fn runIcon(alloc: std.mem.Allocator, name: []const u8) u8 {
    if (unavailableReason()) |reason| return unavailable(reason);

    // Icons and menus at the screen's own resolution instead of a stretched 96 dpi one.
    _ = SetProcessDPIAware();
    tray.name = name;
    tray.instance = GetModuleHandleW(null);
    const class_name = L("UmbilicalTrayWindow");
    const class: WNDCLASSEXW = .{ .lpfnWndProc = windowProc, .hInstance = tray.instance, .lpszClassName = class_name };
    if (RegisterClassExW(&class) == 0) return unavailable("could not register the window class");
    tray.taskbar_created = RegisterWindowMessageW(L("TaskbarCreated"));
    const title = main.utf8ToUtf16Z(alloc, name) catch return unavailable("invalid name");
    // A hidden top-level window rather than a message-only one: only those hear of theme changes and of a new taskbar.
    const window = CreateWindowExW(WS_EX_TOOLWINDOW, class_name, title.ptr, WS_POPUP, 0, 0, 0, 0, null, null, tray.instance, null) orelse
        return unavailable("could not create the window");
    tray.window = window;
    defer _ = DestroyWindow(window);

    tray.light = lightTaskbar();
    var tip: [160]u8 = undefined;
    setWide(&tray.tip, std.fmt.bufPrint(&tip, "Umbilical: {s}", .{name[0..@min(name.len, 100)]}) catch "Umbilical");
    _ = refreshIcon();
    if (tray.icon == null) return unavailable("could not load the icon");

    _ = SetConsoleCtrlHandler(consoleHandler, 1);
    _ = SetUnhandledExceptionFilter(crashFilter);
    var attempt: u32 = 0;
    while (!addIcon()) : (attempt += 1) {
        if (attempt == 20) return unavailable("the taskbar did not accept the icon");
        Sleep(250);
    }
    defer removeIcon();
    writeStdout("ready\n");

    const thread = main.CreateThread(null, 0, stdinThread, null, 0, null) orelse return 1;
    _ = main.CloseHandle(thread);

    var message: MSG = .{};
    while (!tray.quitting) {
        if (GetMessageW(&message, null, 0, 0) <= 0) break;
        _ = TranslateMessage(&message);
        _ = DispatchMessageW(&message);
    }
    return 0;
}

pub fn run(alloc: std.mem.Allocator, args: [][*:0]u16) u8 {
    if (args.len == 0) {
        writeStderr("usage: umbilical-native tray <name> [--test]\n");
        return 1;
    }
    const name = main.utf16ZToUtf8(alloc, args[0]) catch return 1;
    var testing = false;
    for (args[1..]) |raw| {
        const option = main.utf16ZToUtf8(alloc, raw) catch return 1;
        if (std.mem.eql(u8, option, "--test")) {
            testing = true;
        } else {
            writeStderr("error: unknown tray option\n");
            return 1;
        }
    }
    if (testing) {
        var context: TestContext = .{ .name = name };
        writeStdout("ready\n");
        readLines(&context, testLine);
        return 0;
    }
    return runIcon(alloc, name);
}
