//! The status icon's state model, shared by the Windows and Linux helpers: the state lines `serve` and the
//! `--watch` commands send (src/lib/tray.luau), the tooltip and notification they become, and the `--test` mode
//! that echoes them instead of showing an icon (tests/native.luau, serve.luau and watch.luau drive it).

const std = @import("std");


/// The states `serve` sends (waiting, syncing, synced, error) and the ones the `--watch` commands add (building, ok).
pub const Kind = enum { waiting, syncing, synced, @"error", building, ok };

pub const Choice = enum { @"open-folder", @"open-editor", @"copy-port", stop };

pub const TIP_UNITS = 127;
pub const TITLE_UNITS = 63;
pub const BODY_UNITS = 255;

pub const Notification = struct { title: []const u8, body: []const u8 };

pub const State = struct {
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
pub fn firstLine(alloc: std.mem.Allocator, text: []const u8) ![]const u8 {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    const end = std.mem.findAny(u8, trimmed, "\r\n") orelse trimmed.len;
    const line = try alloc.dupe(u8, trimmed[0..end]);
    for (line) |*c| {
        if (c.* < 0x20 or c.* == 0x7F) c.* = ' ';
    }
    return line;
}

/// `text` cut to at most `limit` UTF-16 units, with an ellipsis when something was cut.
pub fn truncate(alloc: std.mem.Allocator, text: []const u8, limit: usize) ![]const u8 {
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
pub fn parseState(alloc: std.mem.Allocator, line: []const u8, name: []const u8) !State {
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

// ---- test mode ------------------------------------------------------------

pub const TestContext = struct {
    name: []const u8,
    port: ?u16 = null,
};

/// What `--test` answers to one line of stdin: lines for stdout and a message for stderr.
pub const TestReply = struct {
    out: []const u8 = "",
    err: []const u8 = "",
};

pub fn testReply(alloc: std.mem.Allocator, context: *TestContext, line: []const u8) TestReply {
    if (std.mem.startsWith(u8, line, "click|")) {
        const choice = std.meta.stringToEnum(Choice, line["click|".len..]) orelse
            return .{ .err = "tray: unknown menu choice\n" };
        // The menu offers "Copy port" only when there is a port.
        if (choice == .@"copy-port" and context.port == null) return .{ .err = "tray: no port to copy\n" };
        return .{ .out = std.fmt.allocPrint(alloc, "{s}\n", .{@tagName(choice)}) catch "" };
    }
    const state = parseState(alloc, line, context.name) catch
        return .{ .err = "tray: ignored a line that is not a state\n" };
    context.port = state.port;
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(alloc, std.fmt.allocPrint(alloc, "applied|{s}|{s}\n", .{ @tagName(state.kind), state.tooltip }) catch "") catch {};
    if (state.notification) |n| {
        out.appendSlice(alloc, std.fmt.allocPrint(alloc, "notify|{s}|{s}\n", .{ n.title, n.body }) catch "") catch {};
    }
    return .{ .out = out.items };
}
