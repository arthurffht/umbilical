//! umbilical-native for Linux (x86_64 and aarch64, static, no libc), with the commands of the Windows and macOS
//! helpers:
//!
//!   watch <root>...           Prints `ready|`, then one `Kind|path` line per change (Created, Deleted, Changed,
//!                             Renamed, Overflow) until stdin closes. inotify, with a watch per folder; polling
//!                             where inotify does not see changes made from elsewhere (network drives, WSL's /mnt,
//!                             FUSE), when the inotify watch limit is reached, or when UMBILICAL_WATCH=poll.
//!   studio <program> <arg>... Runs a program, prints its PID, then `STUDIO exit=N ...`, and exits with its code.
//!   open <file> [line]        Opens a file in UMBILICAL_EDITOR, VS Code (`code -g file:line`) or xdg-open.
//!   tray <name> [--test]      Prints `unavailable|...`: there is no status icon on Linux yet. `--test` runs the
//!                             test mode of the other helpers (native/common/tray_state.zig).

const std = @import("std");
const shared = @import("tray_state");
const linux = std.os.linux;
const IN = linux.IN;

const gpa = std.heap.smp_allocator;
var environ: std.process.Environ = .empty;

// ---- output ---------------------------------------------------------------

fn writeAll(fd: i32, bytes: []const u8) void {
    var off: usize = 0;
    while (off < bytes.len) {
        const rc = linux.write(fd, bytes.ptr + off, bytes.len - off);
        switch (linux.errno(rc)) {
            .SUCCESS => off += rc,
            .INTR => continue,
            else => return,
        }
    }
}

fn writeStdout(bytes: []const u8) void {
    writeAll(1, bytes);
}

fn writeStderr(bytes: []const u8) void {
    writeAll(2, bytes);
}

var out: std.ArrayList(u8) = .empty;

fn emit(kind: []const u8, path: []const u8) void {
    out.appendSlice(gpa, kind) catch return;
    out.append(gpa, '|') catch return;
    out.appendSlice(gpa, path) catch return;
    out.append(gpa, '\n') catch return;
}

fn flush() void {
    if (out.items.len > 0) {
        writeStdout(out.items);
        out.clearRetainingCapacity();
    }
}

// ---- helpers --------------------------------------------------------------

fn getEnv(key: []const u8) ?[]const u8 {
    for (environ.block.slice) |entry_opt| {
        const entry = std.mem.span(entry_opt orelse continue);
        if (entry.len > key.len and entry[key.len] == '=' and std.mem.eql(u8, entry[0..key.len], key)) {
            return entry[key.len + 1 ..];
        }
    }
    return null;
}

fn join(a: std.mem.Allocator, dir: []const u8, name: []const u8) ![:0]u8 {
    if (dir.len > 0 and dir[dir.len - 1] == '/') {
        return std.mem.concatWithSentinel(a, u8, &.{ dir, name }, 0);
    }
    return std.mem.concatWithSentinel(a, u8, &.{ dir, "/", name }, 0);
}

fn statPath(path: [:0]const u8, follow: bool) ?linux.Statx {
    var st: linux.Statx = undefined;
    const flags: u32 = if (follow) 0 else linux.AT.SYMLINK_NOFOLLOW;
    const rc = linux.statx(linux.AT.FDCWD, path.ptr, flags, .{ .TYPE = true, .MTIME = true, .SIZE = true, .INO = true }, &st);
    if (linux.errno(rc) != .SUCCESS) return null;
    return st;
}

fn isDirMode(mode: u16) bool {
    return mode & linux.S.IFMT == linux.S.IFDIR;
}

const Entry = struct {
    name: [:0]u8,
    dtype: u8,
};

/// The entries of a folder (without `.` and `..`), or null when it cannot be read.
fn readDir(a: std.mem.Allocator, path: [:0]const u8) ?[]Entry {
    const fd_rc = linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(fd_rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(fd_rc);
    defer _ = linux.close(fd);
    var list: std.ArrayList(Entry) = .empty;
    var buf: [16384]u8 align(8) = undefined;
    while (true) {
        const n = linux.getdents64(fd, &buf, buf.len);
        switch (linux.errno(n)) {
            .SUCCESS => {},
            .INTR => continue,
            else => return null,
        }
        if (n == 0) break;
        var off: usize = 0;
        while (off < n) {
            const d: *align(1) const linux.dirent64 = @ptrCast(&buf[off]);
            const name_ptr: [*:0]const u8 = @ptrCast(&buf[off + @offsetOf(linux.dirent64, "name")]);
            const name = std.mem.span(name_ptr);
            off += d.reclen;
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            const owned = a.dupeSentinel(u8, name, 0) catch return null;
            list.append(a, .{ .name = owned, .dtype = d.type }) catch return null;
        }
    }
    return list.toOwnedSlice(a) catch null;
}

/// Whether a folder entry is a folder, following symbolic links (a linked folder is watched like a folder).
fn entryIsDir(entry: Entry, full: [:0]const u8) bool {
    return switch (entry.dtype) {
        linux.DT.DIR => true,
        linux.DT.LNK, linux.DT.UNKNOWN => if (statPath(full, true)) |st| isDirMode(st.mode) else false,
        else => false,
    };
}

fn trimRoot(a: std.mem.Allocator, raw: []const u8) ![]u8 {
    var len = raw.len;
    while (len > 1 and raw[len - 1] == '/') len -= 1;
    return a.dupe(u8, raw[0..len]);
}

fn monotonicMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
}

/// Waits up to `timeout_ms` (-1: forever) for stdin or `fd`. Returns false once stdin is closed.
fn waitInput(fd: ?i32, timeout_ms: i32, fd_ready: *bool) bool {
    var fds: [2]linux.pollfd = .{
        .{ .fd = 0, .events = linux.POLL.IN },
        .{ .fd = fd orelse -1, .events = linux.POLL.IN },
    };
    const count: usize = if (fd != null) 2 else 1;
    fd_ready.* = false;
    while (true) {
        const rc = linux.poll(&fds, count, timeout_ms);
        switch (linux.errno(rc)) {
            .SUCCESS => break,
            .INTR => continue,
            else => return false,
        }
    }
    if (fds[0].revents != 0) {
        var buf: [256]u8 = undefined;
        const n = linux.read(0, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS or n == 0) return false;
    }
    if (count == 2 and fds[1].revents != 0) fd_ready.* = true;
    return true;
}

// ---- watch: inotify -------------------------------------------------------

const WATCH_MASK: u32 = IN.CREATE | IN.DELETE | IN.MODIFY | IN.MOVED_FROM | IN.MOVED_TO | IN.DELETE_SELF |
    IN.ONLYDIR;

const Inotify = struct {
    fd: i32,
    roots: []const []const u8,
    /// Watch descriptor -> watched folder (absolute, as reported).
    paths: std.AutoHashMapUnmanaged(i32, []u8) = .empty,
    /// The watch limit was reached: the caller switches to polling.
    limit_reached: bool = false,

    fn addWatch(self: *Inotify, path: [:0]const u8) bool {
        const rc = linux.inotify_add_watch(self.fd, path.ptr, WATCH_MASK);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .NOSPC => {
                self.limit_reached = true;
                return false;
            },
            else => return false,
        }
        const wd: i32 = @intCast(rc);
        const gop = self.paths.getOrPut(gpa, wd) catch return false;
        if (gop.found_existing) {
            const old = gop.value_ptr.*;
            if (std.mem.eql(u8, old, path)) return true;
            // The same folder again below itself: a symbolic link to one of its own ancestors. Walking it would
            // never end (two such links double the walk at every level), so keep the first path.
            if (path.len > old.len and std.mem.startsWith(u8, path, old) and path[old.len] == '/') return false;
            gpa.free(old);
        }
        gop.value_ptr.* = gpa.dupe(u8, path) catch {
            _ = self.paths.remove(wd);
            return false;
        };
        return true;
    }

    /// Watches `dir` and every folder below it. With `report`, also prints `Created` for what is already inside
    /// (made between the folder's creation and its watch).
    fn addTree(self: *Inotify, dir: [:0]const u8, report: bool, depth: u32) void {
        if (depth > 128 or self.limit_reached) return;
        if (!self.addWatch(dir)) return;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const entries = readDir(a, dir) orelse return;
        for (entries) |entry| {
            const full = join(a, dir, entry.name) catch continue;
            if (report) emit("Created", full);
            if (entryIsDir(entry, full)) self.addTree(full, report, depth + 1);
        }
    }

    /// Stops watching `dir` and the folders below it (it was moved away).
    fn removeTree(self: *Inotify, dir: []const u8) void {
        var doomed: std.ArrayList(i32) = .empty;
        defer doomed.deinit(gpa);
        var it = self.paths.iterator();
        while (it.next()) |kv| {
            const p = kv.value_ptr.*;
            if (std.mem.eql(u8, p, dir) or (p.len > dir.len and std.mem.startsWith(u8, p, dir) and p[dir.len] == '/')) {
                doomed.append(gpa, kv.key_ptr.*) catch {};
            }
        }
        for (doomed.items) |wd| {
            _ = linux.inotify_rm_watch(self.fd, wd);
            if (self.paths.fetchRemove(wd)) |kv| gpa.free(kv.value);
        }
    }

    fn overflow(self: *Inotify) void {
        for (self.roots) |root| emit("Overflow", root);
        // Folders made while events were lost have no watch yet.
        for (self.roots) |root| {
            const z = gpa.dupeSentinel(u8, root, 0) catch continue;
            defer gpa.free(z);
            self.addTree(z, false, 0);
        }
    }

    fn handle(self: *Inotify, buf: []const u8) void {
        var off: usize = 0;
        while (off + @sizeOf(linux.inotify_event) <= buf.len) {
            const ev: *align(1) const linux.inotify_event = @ptrCast(&buf[off]);
            const name_start = off + @sizeOf(linux.inotify_event);
            off = name_start + ev.len;
            if (ev.mask & IN.Q_OVERFLOW != 0) {
                self.overflow();
                continue;
            }
            if (ev.mask & IN.IGNORED != 0) {
                if (self.paths.fetchRemove(ev.wd)) |kv| gpa.free(kv.value);
                continue;
            }
            const dir = self.paths.get(ev.wd) orelse continue;
            if (ev.len == 0) continue; // DELETE_SELF of a folder: its parent reports the deletion.
            const raw_name: [*:0]const u8 = @ptrCast(&buf[name_start]);
            const name = std.mem.span(raw_name);
            if (name.len == 0) continue;
            const full = join(gpa, dir, name) catch continue;
            defer gpa.free(full);
            const is_dir = ev.mask & IN.ISDIR != 0;
            if (ev.mask & IN.CREATE != 0) {
                emit("Created", full);
                if (is_dir) self.addTree(full, true, 0);
            } else if (ev.mask & IN.DELETE != 0) {
                emit("Deleted", full);
            } else if (ev.mask & IN.MODIFY != 0) {
                emit("Changed", full);
            } else if (ev.mask & IN.MOVED_FROM != 0) {
                emit("Renamed", full);
                if (is_dir) self.removeTree(full);
            } else if (ev.mask & IN.MOVED_TO != 0) {
                emit("Renamed", full);
                if (is_dir) self.addTree(full, true, 0);
            }
        }
    }
};

/// Returns false when polling should take over (watch limit reached).
fn watchInotify(roots: []const []const u8) bool {
    const fd_rc = linux.inotify_init1(IN.CLOEXEC | IN.NONBLOCK);
    if (linux.errno(fd_rc) != .SUCCESS) return false;
    var state: Inotify = .{ .fd = @intCast(fd_rc), .roots = roots };
    for (roots) |root| {
        const z = gpa.dupeSentinel(u8, root, 0) catch return false;
        state.addTree(z, false, 0);
        gpa.free(z);
    }
    if (state.limit_reached) {
        _ = linux.close(state.fd);
        return false;
    }
    writeStdout("ready|\n");

    var buf: [65536]u8 align(8) = undefined;
    var ready = false;
    while (waitInput(state.fd, -1, &ready)) {
        if (!ready) continue;
        while (true) {
            const n = linux.read(state.fd, &buf, buf.len);
            switch (linux.errno(n)) {
                .SUCCESS => {},
                .INTR => continue,
                else => break, // AGAIN: drained.
            }
            if (n == 0) break;
            state.handle(buf[0..n]);
        }
        flush();
        if (state.limit_reached) {
            _ = linux.close(state.fd);
            return false;
        }
    }
    flush();
    std.process.exit(0);
}

// ---- watch: polling -------------------------------------------------------

const Stamp = struct {
    sec: i64,
    nsec: u32,
    size: u64,
    dir: bool,
};

const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    files: std.StringHashMapUnmanaged(Stamp) = .empty,

    fn init() Snapshot {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    fn deinit(self: *Snapshot) void {
        self.arena.deinit();
    }

    fn scan(self: *Snapshot, dir: [:0]const u8, depth: u32, ancestors: *[130]FolderId) void {
        if (depth > 128) return;
        const a = self.arena.allocator();
        const entries = readDir(a, dir) orelse return;
        for (entries) |entry| {
            const full = join(a, dir, entry.name) catch continue;
            const st = statPath(full, true) orelse continue;
            const is_dir = isDirMode(st.mode);
            self.files.put(a, full, .{ .sec = st.mtime.sec, .nsec = st.mtime.nsec, .size = st.size, .dir = is_dir }) catch continue;
            if (!is_dir) continue;
            // A symbolic link to one of its own ancestors: walking it would never end.
            const id: FolderId = .{ .dev_major = st.dev_major, .dev_minor = st.dev_minor, .ino = st.ino };
            const looped = for (ancestors[0 .. depth + 1]) |seen| {
                if (std.meta.eql(seen, id)) break true;
            } else false;
            if (looped) continue;
            ancestors[depth + 1] = id;
            self.scan(full, depth + 1, ancestors);
        }
    }
};

/// A folder's identity, to notice a symbolic link back to an ancestor.
const FolderId = struct { dev_major: u32 = 0, dev_minor: u32 = 0, ino: u64 = 0 };

fn takeSnapshot(roots: []const []const u8) Snapshot {
    var snap = Snapshot.init();
    for (roots) |root| {
        const z = snap.arena.allocator().dupeSentinel(u8, root, 0) catch continue;
        var ancestors: [130]FolderId = undefined;
        ancestors[0] = if (statPath(z, true)) |st| .{ .dev_major = st.dev_major, .dev_minor = st.dev_minor, .ino = st.ino } else .{};
        snap.scan(z, 0, &ancestors);
    }
    return snap;
}

fn pollIntervalMs() i32 {
    if (getEnv("UMBILICAL_POLL_MS")) |raw| {
        const parsed = std.fmt.parseInt(i32, raw, 10) catch return 300;
        return std.math.clamp(parsed, 20, 60_000);
    }
    return 300;
}

fn watchPoll(roots: []const []const u8, announce_ready: bool) noreturn {
    const interval = pollIntervalMs();
    var previous = takeSnapshot(roots);
    if (announce_ready) {
        writeStdout("ready|\n");
    } else {
        // Polling replaced inotify mid-run: whatever happened meanwhile is unknown.
        for (roots) |root| emit("Overflow", root);
        flush();
    }
    var ignored = false;
    while (waitInput(null, interval, &ignored)) {
        var current = takeSnapshot(roots);
        var it = current.files.iterator();
        while (it.next()) |kv| {
            if (previous.files.get(kv.key_ptr.*)) |old| {
                const now = kv.value_ptr.*;
                if (!now.dir and (old.sec != now.sec or old.nsec != now.nsec or old.size != now.size)) {
                    emit("Changed", kv.key_ptr.*);
                } else if (old.dir != now.dir) {
                    emit("Deleted", kv.key_ptr.*);
                    emit("Created", kv.key_ptr.*);
                }
            } else {
                emit("Created", kv.key_ptr.*);
            }
        }
        var old_it = previous.files.iterator();
        while (old_it.next()) |kv| {
            if (!current.files.contains(kv.key_ptr.*)) emit("Deleted", kv.key_ptr.*);
        }
        flush();
        previous.deinit();
        previous = current;
    }
    flush();
    std.process.exit(0);
}

// Filesystems where inotify only sees changes made by this machine's kernel, not by the other side.
fn needsPolling(path: [:0]const u8) bool {
    var buf: [256]u8 align(8) = undefined;
    const rc = linux.syscall2(.statfs, @intFromPtr(path.ptr), @intFromPtr(&buf));
    if (linux.errno(rc) != .SUCCESS) return false;
    // `f_type` is the first word of `struct statfs` on 64-bit Linux.
    const f_type: u64 = std.mem.readInt(u64, buf[0..8], .little) & 0xFFFF_FFFF;
    return switch (f_type) {
        0x6969, // NFS
        0x517B, // SMB
        0xFF534D42, // CIFS
        0xFE534D42, // SMB2
        0x01021997, // 9P: WSL's /mnt drives
        0x65735546, // FUSE: sshfs, virtiofs shares
        0x5346544E, // NTFS mounted through ntfs-3g/ntfs3 from another OS
        => true,
        else => false,
    };
}

fn runWatch(args: []const [*:0]const u8) u8 {
    if (args.len == 0) {
        writeStderr("usage: umbilical-native watch <root>...\n");
        return 1;
    }
    var roots = gpa.alloc([]const u8, args.len) catch return 1;
    var poll = false;
    for (args, 0..) |raw, i| {
        roots[i] = trimRoot(gpa, std.mem.span(raw)) catch return 1;
        const z = gpa.dupeSentinel(u8, roots[i], 0) catch return 1;
        defer gpa.free(z);
        const st = statPath(z, true) orelse {
            writeStderr("error: cannot open watch root\n");
            return 1;
        };
        if (!isDirMode(st.mode)) {
            writeStderr("error: watch root is not a folder\n");
            return 1;
        }
        if (needsPolling(z)) poll = true;
    }
    const mode = getEnv("UMBILICAL_WATCH") orelse "";
    if (std.mem.eql(u8, mode, "poll")) poll = true;
    if (std.mem.eql(u8, mode, "native")) poll = false;
    if (poll) watchPoll(roots, true);
    if (watchInotify(roots)) return 0;
    writeStderr("warning: the inotify watch limit is reached (raise fs.inotify.max_user_watches); polling instead\n");
    // `ready|` may not have been printed yet if the limit was hit at start.
    watchPoll(roots, true);
}

// ---- processes ------------------------------------------------------------

/// Replaces this process with `argv[0]`, searched on PATH when it has no slash. Returns only on failure.
fn execSearch(argv: [*:null]const ?[*:0]const u8) void {
    const envp: [*:null]const ?[*:0]const u8 = environ.block.slice.ptr;
    const name = std.mem.span(argv[0].?);
    if (std.mem.indexOfScalar(u8, name, '/') != null) {
        _ = linux.execve(argv[0].?, argv, envp);
        return;
    }
    const path_env = getEnv("PATH") orelse "/usr/local/bin:/usr/bin:/bin";
    var it = std.mem.splitScalar(u8, path_env, ':');
    var buf: [4096]u8 = undefined;
    while (it.next()) |dir| {
        if (dir.len == 0 or dir.len + 1 + name.len + 1 > buf.len) continue;
        @memcpy(buf[0..dir.len], dir);
        buf[dir.len] = '/';
        @memcpy(buf[dir.len + 1 ..][0..name.len], name);
        buf[dir.len + 1 + name.len] = 0;
        _ = linux.execve(@ptrCast(&buf), argv, envp);
    }
}

fn onPath(name: []const u8) bool {
    const path_env = getEnv("PATH") orelse return false;
    var it = std.mem.splitScalar(u8, path_env, ':');
    var buf: [4096]u8 = undefined;
    while (it.next()) |dir| {
        if (dir.len == 0 or dir.len + 1 + name.len + 1 > buf.len) continue;
        @memcpy(buf[0..dir.len], dir);
        buf[dir.len] = '/';
        @memcpy(buf[dir.len + 1 ..][0..name.len], name);
        buf[dir.len + 1 + name.len] = 0;
        const z: [:0]const u8 = buf[0 .. dir.len + 1 + name.len :0];
        if (statPath(z, true)) |st| {
            if (!isDirMode(st.mode) and st.mode & 0o111 != 0) return true;
        }
    }
    return false;
}

fn toArgv(a: std.mem.Allocator, items: []const []const u8) ?[*:null]const ?[*:0]const u8 {
    const argv = a.allocSentinel(?[*:0]const u8, items.len, null) catch return null;
    for (items, 0..) |item, i| {
        argv[i] = (a.dupeSentinel(u8, item, 0) catch return null).ptr;
    }
    return argv.ptr;
}

/// Starts a program without waiting for it. False when it could not be started (the exec failure travels back
/// through a close-on-exec pipe).
fn spawnDetached(items: []const []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const argv = toArgv(arena.allocator(), items) orelse return false;
    var pipe_fds: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&pipe_fds, .{ .CLOEXEC = true })) != .SUCCESS) return false;
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return false;
    if (pid == 0) {
        _ = linux.close(pipe_fds[0]);
        _ = linux.setsid();
        execSearch(argv);
        const failed: [1]u8 = .{1};
        _ = linux.write(pipe_fds[1], &failed, 1);
        linux.exit_group(127);
    }
    _ = linux.close(pipe_fds[1]);
    var buf: [1]u8 = undefined;
    var n: usize = 0;
    while (true) {
        n = linux.read(pipe_fds[0], &buf, 1);
        if (linux.errno(n) == .INTR) continue;
        break;
    }
    _ = linux.close(pipe_fds[0]);
    return linux.errno(n) == .SUCCESS and n == 0;
}

fn runStudio(args: []const [*:0]const u8) u8 {
    if (args.len == 0) {
        writeStderr("usage: umbilical-native studio <program> <args>...\n");
        return 1;
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = a.allocSentinel(?[*:0]const u8, args.len, null) catch return 1;
    for (args, 0..) |arg, i| argv[i] = arg;
    const started = monotonicMs();
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) {
        writeStderr("error: fork failed\n");
        return 2;
    }
    if (pid == 0) {
        execSearch(argv.ptr);
        writeStderr("error: failed to launch the program\n");
        linux.exit_group(127);
    }
    const pid_line = std.fmt.allocPrint(a, "{d}\n", .{pid}) catch return 1;
    writeStdout(pid_line);
    var raw_status: i32 = 0;
    while (true) {
        const rc = linux.wait4(@intCast(pid), &raw_status, 0, null);
        if (linux.errno(rc) == .INTR) continue;
        break;
    }
    const status: u32 = @bitCast(raw_status);
    const code: u8 = if (linux.W.IFEXITED(status))
        linux.W.EXITSTATUS(status)
    else if (linux.W.IFSIGNALED(status))
        @truncate(128 + (status & 0x7f))
    else
        1;
    const seconds = @divTrunc(monotonicMs() - started, 1000);
    const summary = std.fmt.allocPrint(a, "STUDIO exit={d} seconds={d} peakMB=0 hidden=0 focusReturned=0\n", .{ code, seconds }) catch return code;
    writeStdout(summary);
    return code;
}

fn isCodeLike(editor: []const u8) bool {
    const base_start = if (std.mem.lastIndexOfScalar(u8, editor, '/')) |i| i + 1 else 0;
    var base = editor[base_start..];
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| base = base[0..dot];
    const names = [_][]const u8{ "code", "cursor", "windsurf", "codium", "code-insiders" };
    for (names) |known| {
        if (std.ascii.eqlIgnoreCase(base, known)) return true;
    }
    return false;
}

fn runOpen(args: []const [*:0]const u8) u8 {
    if (args.len == 0) {
        writeStderr("usage: umbilical-native open <file> [line]\n");
        return 1;
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const file = std.mem.span(args[0]);
    const line: ?[]const u8 = if (args.len >= 2) std.mem.span(args[1]) else null;
    const goto: ?[]const u8 = if (line) |l| std.mem.concat(a, u8, &.{ file, ":", l }) catch null else null;

    if (getEnv("UMBILICAL_EDITOR")) |editor| {
        if (editor.len > 0) {
            const started = if (isCodeLike(editor) and goto != null)
                spawnDetached(&.{ editor, "-g", goto.? })
            else
                spawnDetached(&.{ editor, file });
            return if (started) 0 else 1;
        }
    }
    if (onPath("code")) {
        const started = if (goto) |g| spawnDetached(&.{ "code", "-g", g }) else spawnDetached(&.{ "code", file });
        if (started) return 0;
    }
    return if (spawnDetached(&.{ "xdg-open", file })) 0 else 1;
}

fn runTray(args: []const [*:0]const u8) u8 {
    if (args.len == 0) {
        writeStderr("usage: umbilical-native tray <name> [--test]\n");
        return 1;
    }
    const testing = args.len >= 2 and std.mem.eql(u8, std.mem.span(args[1]), "--test");
    if (!testing) {
        writeStdout("unavailable|no status icon on Linux\n");
        return 0;
    }
    var context: shared.TestContext = .{ .name = std.mem.span(args[0]) };
    writeStdout("ready\n");
    // Lines of stdin until it closes; a line over the limit is dropped.
    var line: [64 * 1024]u8 = undefined;
    var length: usize = 0;
    var dropping = false;
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n = linux.read(0, &chunk, chunk.len);
        switch (linux.errno(n)) {
            .SUCCESS => {},
            .INTR => continue,
            else => break,
        }
        if (n == 0) break;
        for (chunk[0..n]) |byte| {
            if (byte == '\n') {
                const text = std.mem.trimEnd(u8, line[0..length], "\r");
                if (!dropping and text.len > 0) {
                    var arena = std.heap.ArenaAllocator.init(gpa);
                    defer arena.deinit();
                    const reply = shared.testReply(arena.allocator(), &context, text);
                    if (reply.err.len > 0) writeStderr(reply.err);
                    if (reply.out.len > 0) writeStdout(reply.out);
                }
                length = 0;
                dropping = false;
            } else if (length < line.len) {
                line[length] = byte;
                length += 1;
            } else {
                dropping = true;
            }
        }
    }
    return 0;
}

// ---- realpath -------------------------------------------------------------

/// Reads paths from stdin, one per line, and prints each one's canonical path (every symbolic link resolved), or
/// an empty line for a path that cannot be opened. Serve maps events from a linked folder's target back to the
/// path the project uses (src/lib/watcher.luau).
fn runRealpath() u8 {
    var input: std.ArrayList(u8) = .empty;
    var chunk: [16 * 1024]u8 = undefined;
    while (true) {
        const n = linux.read(0, &chunk, chunk.len);
        switch (linux.errno(n)) {
            .SUCCESS => {},
            .INTR => continue,
            else => break,
        }
        if (n == 0) break;
        input.appendSlice(gpa, chunk[0..n]) catch return 1;
    }
    var path: [4096]u8 = undefined;
    var target: [4096]u8 = undefined;
    var lines = std.mem.splitScalar(u8, input.items, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0 and lines.peek() == null) break; // the newline after the last path
        resolve: {
            if (line.len == 0 or line.len >= path.len) break :resolve;
            @memcpy(path[0..line.len], line);
            path[line.len] = 0;
            const fd_rc = linux.open(@ptrCast(&path), .{ .PATH = true, .CLOEXEC = true }, 0);
            if (linux.errno(fd_rc) != .SUCCESS) break :resolve;
            const fd: i32 = @intCast(fd_rc);
            defer _ = linux.close(fd);
            var proc_buf: [64]u8 = undefined;
            const proc = std.fmt.bufPrintSentinel(&proc_buf, "/proc/self/fd/{d}", .{fd}, 0) catch break :resolve;
            const len = linux.readlink(proc.ptr, &target, target.len);
            if (linux.errno(len) != .SUCCESS or len == 0 or len >= target.len) break :resolve;
            out.appendSlice(gpa, target[0..len]) catch return 1;
        }
        out.append(gpa, '\n') catch return 1;
    }
    flush();
    return 0;
}

// ---- main -----------------------------------------------------------------

pub fn main(init: std.process.Init.Minimal) u8 {
    environ = init.environ;
    const argv = init.args.vector;
    if (argv.len < 2) {
        writeStderr("usage: umbilical-native <watch|studio|open|tray|realpath> ...\n");
        return 1;
    }
    const cmd = std.mem.span(argv[1]);
    const rest = argv[2..];
    if (std.mem.eql(u8, cmd, "watch")) return runWatch(rest);
    if (std.mem.eql(u8, cmd, "studio")) return runStudio(rest);
    if (std.mem.eql(u8, cmd, "open")) return runOpen(rest);
    if (std.mem.eql(u8, cmd, "tray")) return runTray(rest);
    if (std.mem.eql(u8, cmd, "realpath")) return runRealpath();
    writeStderr("unknown command (expected watch, studio, open, tray or realpath)\n");
    return 1;
}
