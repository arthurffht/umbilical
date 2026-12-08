const std = @import("std");
const tray = @import("tray.zig");

pub const BOOL = i32;
const BYTE = u8;
pub const WORD = u16;
pub const DWORD = u32;
pub const UINT = u32;
pub const INT = i32;
pub const LONG = i32;
const ULONG_PTR = usize;
const SIZE_T = usize;
pub const HANDLE = *anyopaque;
pub const HWND = *anyopaque;
const HINSTANCE = *anyopaque;
const LPWSTR = [*:0]u16;
pub const LPCWSTR = [*:0]const u16;
const LPSTR = [*]u8;
const LPCSTR = [*]const u8;
const LPVOID = ?*anyopaque;
const LPCVOID = ?*const anyopaque;

pub const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));
pub const STD_INPUT_HANDLE: DWORD = @bitCast(@as(i32, -10));
const STD_OUTPUT_HANDLE: DWORD = @bitCast(@as(i32, -11));
const STD_ERROR_HANDLE: DWORD = @bitCast(@as(i32, -12));

const INFINITE: DWORD = 0xFFFFFFFF;
const WAIT_OBJECT_0: DWORD = 0;

const CP_UTF8: UINT = 65001;

const FILE_LIST_DIRECTORY: DWORD = 0x0001;
const FILE_SHARE_READ: DWORD = 0x00000001;
const FILE_SHARE_WRITE: DWORD = 0x00000002;
const FILE_SHARE_DELETE: DWORD = 0x00000004;
const OPEN_EXISTING: DWORD = 3;
const FILE_FLAG_BACKUP_SEMANTICS: DWORD = 0x02000000;
const FILE_FLAG_OVERLAPPED: DWORD = 0x40000000;

const FILE_NOTIFY_CHANGE_FILE_NAME: DWORD = 0x00000001;
const FILE_NOTIFY_CHANGE_DIR_NAME: DWORD = 0x00000002;
const FILE_NOTIFY_CHANGE_SIZE: DWORD = 0x00000008;
const FILE_NOTIFY_CHANGE_LAST_WRITE: DWORD = 0x00000010;

const FILE_ACTION_ADDED: DWORD = 1;
const FILE_ACTION_REMOVED: DWORD = 2;
const FILE_ACTION_MODIFIED: DWORD = 3;
const FILE_ACTION_RENAMED_OLD_NAME: DWORD = 4;
const FILE_ACTION_RENAMED_NEW_NAME: DWORD = 5;

const ERROR_INVALID_PARAMETER: DWORD = 87;
const ERROR_IO_PENDING: DWORD = 997;
const ERROR_NOTIFY_ENUM_DIR: DWORD = 1022;

const STARTF_USESHOWWINDOW: DWORD = 0x00000001;
const STARTF_FORCEOFFFEEDBACK: DWORD = 0x00000080;
const CREATE_NO_WINDOW: DWORD = 0x08000000;
const SW_HIDE: INT = 0;
const SW_SHOWNORMAL: INT = 1;

const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: DWORD = 0x00002000;
const JobObjectExtendedLimitInformation: INT = 9;

const OVERLAPPED = extern struct {
    Internal: ULONG_PTR = 0,
    InternalHigh: ULONG_PTR = 0,
    Offset: DWORD = 0,
    OffsetHigh: DWORD = 0,
    hEvent: ?HANDLE = null,
};

const FILE_NOTIFY_INFORMATION = extern struct {
    NextEntryOffset: DWORD,
    Action: DWORD,
    FileNameLength: DWORD,
    FileName: [1]u16,
};

const STARTUPINFOW = extern struct {
    cb: DWORD = @sizeOf(STARTUPINFOW),
    lpReserved: ?LPWSTR = null,
    lpDesktop: ?LPWSTR = null,
    lpTitle: ?LPWSTR = null,
    dwX: DWORD = 0,
    dwY: DWORD = 0,
    dwXSize: DWORD = 0,
    dwYSize: DWORD = 0,
    dwXCountChars: DWORD = 0,
    dwYCountChars: DWORD = 0,
    dwFillAttribute: DWORD = 0,
    dwFlags: DWORD = 0,
    wShowWindow: WORD = 0,
    cbReserved2: WORD = 0,
    lpReserved2: ?*BYTE = null,
    hStdInput: ?HANDLE = null,
    hStdOutput: ?HANDLE = null,
    hStdError: ?HANDLE = null,
};

const PROCESS_INFORMATION = extern struct {
    hProcess: ?HANDLE = null,
    hThread: ?HANDLE = null,
    dwProcessId: DWORD = 0,
    dwThreadId: DWORD = 0,
};

const IO_COUNTERS = extern struct {
    ReadOperationCount: u64 = 0,
    WriteOperationCount: u64 = 0,
    OtherOperationCount: u64 = 0,
    ReadTransferCount: u64 = 0,
    WriteTransferCount: u64 = 0,
    OtherTransferCount: u64 = 0,
};

const JOBOBJECT_BASIC_LIMIT_INFORMATION = extern struct {
    PerProcessUserTimeLimit: i64 = 0,
    PerJobUserTimeLimit: i64 = 0,
    LimitFlags: DWORD = 0,
    MinimumWorkingSetSize: SIZE_T = 0,
    MaximumWorkingSetSize: SIZE_T = 0,
    ActiveProcessLimit: DWORD = 0,
    Affinity: ULONG_PTR = 0,
    PriorityClass: DWORD = 0,
    SchedulingClass: DWORD = 0,
};

const JOBOBJECT_EXTENDED_LIMIT_INFORMATION = extern struct {
    BasicLimitInformation: JOBOBJECT_BASIC_LIMIT_INFORMATION = .{},
    IoInfo: IO_COUNTERS = .{},
    ProcessMemoryLimit: SIZE_T = 0,
    JobMemoryLimit: SIZE_T = 0,
    PeakProcessMemoryUsed: SIZE_T = 0,
    PeakJobMemoryUsed: SIZE_T = 0,
};

const PROCESS_MEMORY_COUNTERS = extern struct {
    cb: DWORD = @sizeOf(PROCESS_MEMORY_COUNTERS),
    PageFaultCount: DWORD = 0,
    PeakWorkingSetSize: SIZE_T = 0,
    WorkingSetSize: SIZE_T = 0,
    QuotaPeakPagedPoolUsage: SIZE_T = 0,
    QuotaPagedPoolUsage: SIZE_T = 0,
    QuotaPeakNonPagedPoolUsage: SIZE_T = 0,
    QuotaNonPagedPoolUsage: SIZE_T = 0,
    PagefileUsage: SIZE_T = 0,
    PeakPagefileUsage: SIZE_T = 0,
};

const WNDENUMPROC = *const fn (HWND, isize) callconv(.winapi) BOOL;
const LPTHREAD_START_ROUTINE = *const fn (?*anyopaque) callconv(.winapi) DWORD;

extern "kernel32" fn GetCommandLineW() callconv(.winapi) LPCWSTR;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
extern "kernel32" fn GetFileType(hFile: HANDLE) callconv(.winapi) DWORD;
const FILE_TYPE_PIPE: DWORD = 3;
pub extern "kernel32" fn GetStdHandle(nStdHandle: DWORD) callconv(.winapi) HANDLE;
pub extern "kernel32" fn ReadFile(hFile: HANDLE, lpBuffer: [*]u8, nNumberOfBytesToRead: DWORD, lpNumberOfBytesRead: ?*DWORD, lpOverlapped: ?*OVERLAPPED) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(hFile: HANDLE, lpBuffer: [*]const u8, nNumberOfBytesToWrite: DWORD, lpNumberOfBytesWritten: ?*DWORD, lpOverlapped: ?*OVERLAPPED) callconv(.winapi) BOOL;
pub extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn CreateFileW(lpFileName: LPCWSTR, dwDesiredAccess: DWORD, dwShareMode: DWORD, lpSecurityAttributes: ?*anyopaque, dwCreationDisposition: DWORD, dwFlagsAndAttributes: DWORD, hTemplateFile: ?HANDLE) callconv(.winapi) HANDLE;
extern "kernel32" fn GetFullPathNameW(lpFileName: LPCWSTR, nBufferLength: DWORD, lpBuffer: [*]u16, lpFilePart: ?*?LPWSTR) callconv(.winapi) DWORD;
extern "kernel32" fn CreateIoCompletionPort(FileHandle: HANDLE, ExistingCompletionPort: ?HANDLE, CompletionKey: ULONG_PTR, NumberOfConcurrentThreads: DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetQueuedCompletionStatus(CompletionPort: HANDLE, lpNumberOfBytesTransferred: *DWORD, lpCompletionKey: *ULONG_PTR, lpOverlapped: *?*OVERLAPPED, dwMilliseconds: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn PostQueuedCompletionStatus(CompletionPort: HANDLE, dwNumberOfBytesTransferred: DWORD, dwCompletionKey: ULONG_PTR, lpOverlapped: ?*OVERLAPPED) callconv(.winapi) BOOL;
extern "kernel32" fn ReadDirectoryChangesW(hDirectory: HANDLE, lpBuffer: [*]u8, nBufferLength: DWORD, bWatchSubtree: BOOL, dwNotifyFilter: DWORD, lpBytesReturned: ?*DWORD, lpOverlapped: ?*OVERLAPPED, lpCompletionRoutine: ?*anyopaque) callconv(.winapi) BOOL;
pub extern "kernel32" fn CreateThread(lpThreadAttributes: ?*anyopaque, dwStackSize: SIZE_T, lpStartAddress: LPTHREAD_START_ROUTINE, lpParameter: ?*anyopaque, dwCreationFlags: DWORD, lpThreadId: ?*DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn WideCharToMultiByte(CodePage: UINT, dwFlags: DWORD, lpWideCharStr: [*]const u16, cchWideChar: INT, lpMultiByteStr: ?[*]u8, cbMultiByte: INT, lpDefaultChar: ?[*]const u8, lpUsedDefaultChar: ?*BOOL) callconv(.winapi) INT;
extern "kernel32" fn MultiByteToWideChar(CodePage: UINT, dwFlags: DWORD, lpMultiByteStr: [*]const u8, cbMultiByte: INT, lpWideCharStr: ?[*]u16, cchWideChar: INT) callconv(.winapi) INT;
extern "kernel32" fn CreateProcessW(lpApplicationName: ?LPCWSTR, lpCommandLine: ?LPWSTR, lpProcessAttributes: ?*anyopaque, lpThreadAttributes: ?*anyopaque, bInheritHandles: BOOL, dwCreationFlags: DWORD, lpEnvironment: ?*anyopaque, lpCurrentDirectory: ?LPCWSTR, lpStartupInfo: *STARTUPINFOW, lpProcessInformation: *PROCESS_INFORMATION) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetExitCodeProcess(hProcess: HANDLE, lpExitCode: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn ExitProcess(uExitCode: UINT) callconv(.winapi) noreturn;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) DWORD;
extern "kernel32" fn CreateJobObjectW(lpJobAttributes: ?*anyopaque, lpName: ?LPCWSTR) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetInformationJobObject(hJob: HANDLE, JobObjectInformationClass: INT, lpJobObjectInformation: *anyopaque, cbJobObjectInformationLength: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn AssignProcessToJobObject(hJob: HANDLE, hProcess: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn K32GetProcessMemoryInfo(Process: HANDLE, ppsmemCounters: *PROCESS_MEMORY_COUNTERS, cb: DWORD) callconv(.winapi) BOOL;
const RESWSTR = [*:0]align(1) const u16;

pub extern "kernel32" fn GetEnvironmentVariableW(lpName: LPCWSTR, lpBuffer: ?[*]u16, nSize: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn SearchPathW(lpPath: ?LPCWSTR, lpFileName: LPCWSTR, lpExtension: ?LPCWSTR, nBufferLength: DWORD, lpBuffer: [*]u16, lpFilePart: ?*?LPWSTR) callconv(.winapi) DWORD;
extern "kernel32" fn GetFileAttributesW(lpFileName: LPCWSTR) callconv(.winapi) DWORD;
extern "kernel32" fn GetFinalPathNameByHandleW(hFile: HANDLE, lpszFilePath: [*]u16, cchFilePath: DWORD, dwFlags: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn BeginUpdateResourceW(pFileName: LPCWSTR, bDeleteExistingResources: BOOL) callconv(.winapi) ?HANDLE;
extern "kernel32" fn UpdateResourceW(hUpdate: HANDLE, lpType: RESWSTR, lpName: RESWSTR, wLanguage: WORD, lpData: ?*const anyopaque, cb: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn EndUpdateResourceW(hUpdate: HANDLE, fDiscard: BOOL) callconv(.winapi) BOOL;

const GENERIC_READ: DWORD = 0x80000000;
const FILE_ATTRIBUTE_NORMAL: DWORD = 0x00000080;
const LANG_EN_US: WORD = 0x0409;
const RT_ICON_ID: usize = 3;
const RT_GROUP_ICON_ID: usize = 14;
const RT_VERSION_ID: usize = 16;

extern "user32" fn EnumWindows(lpEnumFunc: WNDENUMPROC, lParam: isize) callconv(.winapi) BOOL;
extern "user32" fn GetWindowThreadProcessId(hWnd: HWND, lpdwProcessId: ?*DWORD) callconv(.winapi) DWORD;
extern "user32" fn IsWindowVisible(hWnd: HWND) callconv(.winapi) BOOL;
extern "user32" fn ShowWindow(hWnd: HWND, nCmdShow: INT) callconv(.winapi) BOOL;
extern "user32" fn GetForegroundWindow() callconv(.winapi) ?HWND;
extern "user32" fn SetForegroundWindow(hWnd: HWND) callconv(.winapi) BOOL;
extern "user32" fn IsWindow(hWnd: ?HWND) callconv(.winapi) BOOL;
extern "user32" fn AttachThreadInput(idAttach: DWORD, idAttachTo: DWORD, fAttach: BOOL) callconv(.winapi) BOOL;

extern "shell32" fn CommandLineToArgvW(lpCmdLine: LPCWSTR, pNumArgs: *c_int) callconv(.winapi) ?[*][*:0]u16;
extern "shell32" fn LocalFree(hMem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "shell32" fn ShellExecuteW(hwnd: ?HWND, lpOperation: ?LPCWSTR, lpFile: LPCWSTR, lpParameters: ?LPCWSTR, lpDirectory: ?LPCWSTR, nShowCmd: INT) callconv(.winapi) HINSTANCE;

fn writeAll(handle: HANDLE, bytes: []const u8) void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        var written: DWORD = 0;
        const chunk: DWORD = @intCast(@min(bytes.len - offset, 65536));
        if (WriteFile(handle, bytes.ptr + offset, chunk, &written, null) == 0 or written == 0) {
            break;
        }
        offset += written;
    }
}

pub fn writeStdout(bytes: []const u8) void {
    const h = GetStdHandle(STD_OUTPUT_HANDLE);
    if (h != INVALID_HANDLE_VALUE) {
        writeAll(h, bytes);
    }
}

pub fn writeStderr(bytes: []const u8) void {
    const h = GetStdHandle(STD_ERROR_HANDLE);
    if (h != INVALID_HANDLE_VALUE) {
        writeAll(h, bytes);
    }
}

fn utf16SliceToUtf8(alloc: std.mem.Allocator, wide: []const u16) ![]u8 {
    if (wide.len == 0) return try alloc.alloc(u8, 0);
    const needed = WideCharToMultiByte(CP_UTF8, 0, wide.ptr, @intCast(wide.len), null, 0, null, null);
    if (needed <= 0) return error.Utf8ConvertFailed;
    const buf = try alloc.alloc(u8, @intCast(needed));
    const wrote = WideCharToMultiByte(CP_UTF8, 0, wide.ptr, @intCast(wide.len), buf.ptr, needed, null, null);
    if (wrote <= 0) return error.Utf8ConvertFailed;
    return buf[0..@intCast(wrote)];
}

pub fn utf16ZToUtf8(alloc: std.mem.Allocator, wide: [*:0]const u16) ![]u8 {
    var len: usize = 0;
    while (wide[len] != 0) : (len += 1) {}
    return utf16SliceToUtf8(alloc, wide[0..len]);
}

pub fn utf8ToUtf16Z(alloc: std.mem.Allocator, utf8: []const u8) ![:0]u16 {
    if (utf8.len == 0) {
        const empty = try alloc.allocSentinel(u16, 0, 0);
        return empty;
    }
    const needed = MultiByteToWideChar(CP_UTF8, 0, utf8.ptr, @intCast(utf8.len), null, 0);
    if (needed <= 0) return error.Utf16ConvertFailed;
    const buf = try alloc.allocSentinel(u16, @intCast(needed), 0);
    const wrote = MultiByteToWideChar(CP_UTF8, 0, utf8.ptr, @intCast(utf8.len), buf.ptr, needed);
    if (wrote <= 0) return error.Utf16ConvertFailed;
    buf[@intCast(wrote)] = 0;
    return buf;
}

fn utf16Len(s: [*:0]const u16) usize {
    var n: usize = 0;
    while (s[n] != 0) : (n += 1) {}
    return n;
}

fn utf16EqlIgnoreCase(a: []const u16, comptime b_ascii: []const u8) bool {
    if (a.len != b_ascii.len) return false;
    for (a, b_ascii) |ca, cb| {
        const lower_a: u16 = if (ca >= 'A' and ca <= 'Z') ca + 32 else ca;
        const lower_b: u16 = if (cb >= 'A' and cb <= 'Z') cb + 32 else cb;
        if (lower_a != lower_b) return false;
    }
    return true;
}

fn appendQuotedArg(list: *std.ArrayList(u16), alloc: std.mem.Allocator, arg: []const u16) !void {
    var needs_quotes = arg.len == 0;
    if (!needs_quotes) {
        for (arg) |c| {
            if (c == ' ' or c == '\t' or c == '"') {
                needs_quotes = true;
                break;
            }
        }
    }
    if (!needs_quotes) {
        try list.appendSlice(alloc, arg);
        return;
    }
    try list.append(alloc, '"');
    var backslashes: usize = 0;
    for (arg) |c| {
        if (c == '\\') {
            backslashes += 1;
        } else if (c == '"') {
            var j: usize = 0;
            while (j < backslashes * 2 + 1) : (j += 1) {
                try list.append(alloc, '\\');
            }
            try list.append(alloc, '"');
            backslashes = 0;
        } else {
            var j: usize = 0;
            while (j < backslashes) : (j += 1) {
                try list.append(alloc, '\\');
            }
            backslashes = 0;
            try list.append(alloc, c);
        }
    }
    var j: usize = 0;
    while (j < backslashes * 2) : (j += 1) {
        try list.append(alloc, '\\');
    }
    try list.append(alloc, '"');
}

// ---- watch ----------------------------------------------------------------

const LARGE_BUF_SIZE: usize = 256 * 1024;
const SMALL_BUF_SIZE: usize = 64 * 1024;
const NOTIFY_FILTER: DWORD =
    FILE_NOTIFY_CHANGE_FILE_NAME |
    FILE_NOTIFY_CHANGE_DIR_NAME |
    FILE_NOTIFY_CHANGE_SIZE |
    FILE_NOTIFY_CHANGE_LAST_WRITE;

const WatchRoot = struct {
    handle: HANDLE,
    overlapped: OVERLAPPED = .{},
    buf_len: DWORD = LARGE_BUF_SIZE,
    buf: []align(4) u8,
    root_utf8: []u8,
    needs_slash: bool,
    active: bool = true,
};

fn armWatch(root: *WatchRoot) DWORD {
    root.overlapped = .{};
    const ok = ReadDirectoryChangesW(
        root.handle,
        root.buf.ptr,
        root.buf_len,
        1,
        NOTIFY_FILTER,
        null,
        &root.overlapped,
        null,
    );
    if (ok != 0) return 0;
    const err = GetLastError();
    if (err == ERROR_IO_PENDING) return 0;
    if (err == ERROR_INVALID_PARAMETER and root.buf_len > SMALL_BUF_SIZE) {
        root.buf_len = SMALL_BUF_SIZE;
        root.overlapped = .{};
        const ok2 = ReadDirectoryChangesW(
            root.handle,
            root.buf.ptr,
            root.buf_len,
            1,
            NOTIFY_FILTER,
            null,
            &root.overlapped,
            null,
        );
        if (ok2 != 0) return 0;
        const err2 = GetLastError();
        if (err2 == ERROR_IO_PENDING) return 0;
        return err2;
    }
    return err;
}

fn stdinMonitorThread(param: ?*anyopaque) callconv(.winapi) DWORD {
    const iocp: HANDLE = @ptrCast(param.?);
    const stdin_handle = GetStdHandle(STD_INPUT_HANDLE);
    if (stdin_handle != INVALID_HANDLE_VALUE) {
        var buf: [256]u8 = undefined;
        while (true) {
            var read_bytes: DWORD = 0;
            const ok = ReadFile(stdin_handle, &buf, buf.len, &read_bytes, null);
            if (ok == 0 or read_bytes == 0) break;
        }
    }
    _ = PostQueuedCompletionStatus(iocp, 0, 0, null);
    return 0;
}

fn runWatch(alloc: std.mem.Allocator, args: [][*:0]u16) u8 {
    if (args.len == 0) {
        writeStderr("usage: umbilical-native watch <root>...\n");
        return 1;
    }

    const iocp = CreateIoCompletionPort(INVALID_HANDLE_VALUE, null, 0, 1) orelse {
        writeStderr("error: CreateIoCompletionPort failed\n");
        return 1;
    };
    defer _ = CloseHandle(iocp);

    var roots = alloc.alloc(WatchRoot, args.len) catch return 1;
    var active_count: usize = 0;

    for (args, 0..) |raw_arg, idx| {
        var full_w: [32768]u16 = undefined;
        const full_len = GetFullPathNameW(raw_arg, full_w.len, &full_w, null);
        const wide_slice: []const u16 = if (full_len > 0 and full_len < full_w.len)
            full_w[0..full_len]
        else
            raw_arg[0..utf16Len(raw_arg)];

        // Strip trailing backslash unless drive root like "C:\".
        var clean_len = wide_slice.len;
        while (clean_len > 3 and (wide_slice[clean_len - 1] == '\\' or wide_slice[clean_len - 1] == '/')) {
            clean_len -= 1;
        }
        const clean_w = alloc.allocSentinel(u16, clean_len, 0) catch return 1;
        @memcpy(clean_w[0..clean_len], wide_slice[0..clean_len]);
        clean_w[clean_len] = 0;

        const dir_handle = CreateFileW(
            clean_w.ptr,
            FILE_LIST_DIRECTORY,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            null,
            OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED,
            null,
        );
        if (dir_handle == INVALID_HANDLE_VALUE) {
            writeStderr("error: cannot open watch root\n");
            return 1;
        }

        if (CreateIoCompletionPort(dir_handle, iocp, idx + 1, 1) == null) {
            writeStderr("error: cannot bind watch root to IOCP\n");
            _ = CloseHandle(dir_handle);
            return 1;
        }

        const root_utf8 = utf16SliceToUtf8(alloc, clean_w[0..clean_len]) catch return 1;
        const buf = alloc.alignedAlloc(u8, .fromByteUnits(4), LARGE_BUF_SIZE) catch return 1;

        roots[idx] = .{
            .handle = dir_handle,
            .buf = buf,
            .root_utf8 = root_utf8,
            .needs_slash = !(root_utf8.len > 0 and root_utf8[root_utf8.len - 1] == '\\'),
        };

        const arm_err = armWatch(&roots[idx]);
        if (arm_err != 0) {
            writeStderr("error: ReadDirectoryChangesW failed\n");
            return 1;
        }
        active_count += 1;
    }

    writeStdout("ready|\n");

    if (CreateThread(null, 0, stdinMonitorThread, iocp, 0, null)) |th| {
        _ = CloseHandle(th);
    } else {
        return 1;
    }

    const scratch = alloc.alignedAlloc(u8, .fromByteUnits(4), LARGE_BUF_SIZE) catch return 1;
    var out_buf: std.ArrayList(u8) = .empty;
    var utf8_tmp = alloc.alloc(u8, 65536) catch return 1;

    while (active_count > 0) {
        var bytes_transferred: DWORD = 0;
        var completion_key: ULONG_PTR = 0;
        var ov_ptr: ?*OVERLAPPED = null;
        const ok = GetQueuedCompletionStatus(iocp, &bytes_transferred, &completion_key, &ov_ptr, INFINITE);

        if (completion_key == 0 and ok != 0) {
            // Stdin closed.
            break;
        }

        if (ok == 0) {
            const err = GetLastError();
            if (ov_ptr == null or completion_key == 0 or completion_key > roots.len) {
                break;
            }
            const root = &roots[completion_key - 1];
            if (err == ERROR_NOTIFY_ENUM_DIR) {
                out_buf.clearRetainingCapacity();
                out_buf.appendSlice(alloc, "Overflow|") catch {};
                out_buf.appendSlice(alloc, root.root_utf8) catch {};
                out_buf.append(alloc, '\n') catch {};
                writeStdout(out_buf.items);
                if (armWatch(root) != 0) {
                    root.active = false;
                    _ = CloseHandle(root.handle);
                    active_count -= 1;
                }
            } else {
                root.active = false;
                _ = CloseHandle(root.handle);
                active_count -= 1;
            }
            continue;
        }

        if (completion_key == 0 or completion_key > roots.len) continue;
        const root = &roots[completion_key - 1];
        if (!root.active) continue;

        if (bytes_transferred == 0) {
            out_buf.clearRetainingCapacity();
            out_buf.appendSlice(alloc, "Overflow|") catch {};
            out_buf.appendSlice(alloc, root.root_utf8) catch {};
            out_buf.append(alloc, '\n') catch {};
            writeStdout(out_buf.items);
            if (armWatch(root) != 0) {
                root.active = false;
                _ = CloseHandle(root.handle);
                active_count -= 1;
            }
            continue;
        }

        const packet_len: usize = @min(@as(usize, bytes_transferred), scratch.len);
        @memcpy(scratch[0..packet_len], root.buf[0..packet_len]);

        // Re-arm immediately before formatting/writing stdout so the kernel keeps an active IRP.
        const rearm_err = armWatch(root);

        out_buf.clearRetainingCapacity();
        var offset: usize = 0;
        while (offset + @offsetOf(FILE_NOTIFY_INFORMATION, "FileName") <= packet_len) {
            const info: *const FILE_NOTIFY_INFORMATION = @ptrCast(@alignCast(scratch.ptr + offset));
            const kind_str: ?[]const u8 = switch (info.Action) {
                FILE_ACTION_ADDED => "Created",
                FILE_ACTION_REMOVED => "Deleted",
                FILE_ACTION_MODIFIED => "Changed",
                FILE_ACTION_RENAMED_OLD_NAME, FILE_ACTION_RENAMED_NEW_NAME => "Renamed",
                else => null,
            };
            if (kind_str) |k| {
                const name_bytes = @as(usize, info.FileNameLength);
                const name_start = offset + @offsetOf(FILE_NOTIFY_INFORMATION, "FileName");
                if (name_start + name_bytes <= packet_len and name_bytes >= 2) {
                    const wide_ptr: [*]const u16 = @ptrCast(@alignCast(scratch.ptr + name_start));
                    const wide_count: INT = @intCast(name_bytes / 2);
                    const need = WideCharToMultiByte(CP_UTF8, 0, wide_ptr, wide_count, null, 0, null, null);
                    if (need > 0) {
                        const need_usize: usize = @intCast(need);
                        if (need_usize > utf8_tmp.len) {
                            utf8_tmp = alloc.alloc(u8, need_usize) catch break;
                        }
                        const wrote = WideCharToMultiByte(CP_UTF8, 0, wide_ptr, wide_count, utf8_tmp.ptr, need, null, null);
                        if (wrote > 0) {
                            out_buf.appendSlice(alloc, k) catch break;
                            out_buf.append(alloc, '|') catch break;
                            out_buf.appendSlice(alloc, root.root_utf8) catch break;
                            if (root.needs_slash) {
                                out_buf.append(alloc, '\\') catch break;
                            }
                            out_buf.appendSlice(alloc, utf8_tmp[0..@intCast(wrote)]) catch break;
                            out_buf.append(alloc, '\n') catch break;
                        }
                    }
                }
            }
            if (info.NextEntryOffset == 0) break;
            offset += info.NextEntryOffset;
        }

        if (rearm_err == ERROR_NOTIFY_ENUM_DIR) {
            out_buf.appendSlice(alloc, "Overflow|") catch {};
            out_buf.appendSlice(alloc, root.root_utf8) catch {};
            out_buf.append(alloc, '\n') catch {};
        } else if (rearm_err != 0) {
            root.active = false;
            _ = CloseHandle(root.handle);
            active_count -= 1;
        }

        if (out_buf.items.len > 0) {
            writeStdout(out_buf.items);
        }
    }

    return 0;
}

// ---- studio ---------------------------------------------------------------

const HideContext = struct {
    studio_pid: DWORD,
    hidden: u32 = 0,
};

fn enumHideCallback(hwnd: HWND, lparam: isize) callconv(.winapi) BOOL {
    const ctx: *HideContext = @ptrFromInt(@as(usize, @bitCast(lparam)));
    var pid: DWORD = 0;
    _ = GetWindowThreadProcessId(hwnd, &pid);
    if (pid == ctx.studio_pid and IsWindowVisible(hwnd) != 0) {
        _ = ShowWindow(hwnd, SW_HIDE);
        ctx.hidden += 1;
    }
    return 1;
}

fn hideAll(studio_pid: DWORD) u32 {
    var ctx = HideContext{ .studio_pid = studio_pid };
    _ = EnumWindows(enumHideCallback, @bitCast(@intFromPtr(&ctx)));
    return ctx.hidden;
}

fn restoreFocus(target: ?HWND) bool {
    const t = target orelse return false;
    if (IsWindow(t) == 0) return false;
    const fg = GetForegroundWindow();
    var dummy: DWORD = 0;
    const fg_thread: DWORD = if (fg) |f| GetWindowThreadProcessId(f, &dummy) else 0;
    const me = GetCurrentThreadId();
    const attached = fg_thread != 0 and fg_thread != me and AttachThreadInput(me, fg_thread, 1) != 0;
    const ok = SetForegroundWindow(t) != 0;
    if (attached) {
        _ = AttachThreadInput(me, fg_thread, 0);
    }
    return ok;
}

fn runStudio(alloc: std.mem.Allocator, args: [][*:0]u16) u8 {
    if (args.len == 0) {
        writeStderr("usage: umbilical-native studio <exe> <args>...\n");
        return 1;
    }

    var cmdline: std.ArrayList(u16) = .empty;
    for (args, 0..) |arg, i| {
        if (i > 0) cmdline.append(alloc, ' ') catch return 1;
        appendQuotedArg(&cmdline, alloc, arg[0..utf16Len(arg)]) catch return 1;
    }
    cmdline.append(alloc, 0) catch return 1;

    var user_window = GetForegroundWindow();
    const start_ms = GetTickCount64();

    var si = STARTUPINFOW{
        .dwFlags = STARTF_USESHOWWINDOW | STARTF_FORCEOFFFEEDBACK,
        .wShowWindow = SW_HIDE,
    };
    var pi = PROCESS_INFORMATION{};
    const ok = CreateProcessW(
        null,
        @ptrCast(cmdline.items.ptr),
        null,
        null,
        0,
        0,
        null,
        null,
        &si,
        &pi,
    );
    if (ok == 0 or pi.hProcess == null) {
        writeStderr("error: CreateProcessW failed\n");
        return 2;
    }
    const hProcess = pi.hProcess.?;
    if (pi.hThread) |ht| {
        _ = CloseHandle(ht);
    }

    // Best-effort job object so killing umbilical-native also kills Studio.
    const job = CreateJobObjectW(null, null);
    if (job) |j| {
        var jeli = JOBOBJECT_EXTENDED_LIMIT_INFORMATION{};
        jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (SetInformationJobObject(j, JobObjectExtendedLimitInformation, &jeli, @sizeOf(JOBOBJECT_EXTENDED_LIMIT_INFORMATION)) != 0) {
            _ = AssignProcessToJobObject(j, hProcess);
        }
    }

    var pid_buf: [64]u8 = undefined;
    const pid_line = std.fmt.bufPrint(&pid_buf, "{d}\n", .{pi.dwProcessId}) catch return 1;
    writeStdout(pid_line);

    var hidden: u32 = 0;
    var focus_returned: u32 = 0;

    while (true) {
        hidden += hideAll(pi.dwProcessId);
        if (GetForegroundWindow()) |fg| {
            var fg_pid: DWORD = 0;
            _ = GetWindowThreadProcessId(fg, &fg_pid);
            if (fg_pid == pi.dwProcessId) {
                if (restoreFocus(user_window)) {
                    focus_returned += 1;
                }
            } else {
                user_window = fg;
            }
        }
        const elapsed_ms = GetTickCount64() - start_ms;
        const wait_ms: DWORD = if (elapsed_ms < 20_000) 10 else 50;
        if (WaitForSingleObject(hProcess, wait_ms) == WAIT_OBJECT_0) {
            break;
        }
    }

    var exit_code: DWORD = 0;
    _ = GetExitCodeProcess(hProcess, &exit_code);

    var pmc = PROCESS_MEMORY_COUNTERS{};
    var peak_mb: usize = 0;
    if (K32GetProcessMemoryInfo(hProcess, &pmc, @sizeOf(PROCESS_MEMORY_COUNTERS)) != 0) {
        peak_mb = pmc.PeakWorkingSetSize / (1024 * 1024);
    }

    const seconds = (GetTickCount64() - start_ms) / 1000;
    var summary_buf: [256]u8 = undefined;
    const summary = std.fmt.bufPrint(
        &summary_buf,
        "STUDIO exit={d} seconds={d} peakMB={d} hidden={d} focusReturned={d}\n",
        .{ exit_code, seconds, peak_mb, hidden, focus_returned },
    ) catch "";
    writeStdout(summary);

    _ = CloseHandle(hProcess);
    if (job) |j| {
        _ = CloseHandle(j);
    }
    ExitProcess(exit_code);
}

// ---- open -----------------------------------------------------------------

fn isCodeLikeEditor(editor_w: []const u16) bool {
    var start: usize = 0;
    for (editor_w, 0..) |c, i| {
        if (c == '\\' or c == '/') start = i + 1;
    }
    var end: usize = editor_w.len;
    // Strip .exe or .cmd suffix
    if (end > 4 and editor_w[end - 4] == '.') {
        const ext = editor_w[end - 4 .. end];
        if (utf16EqlIgnoreCase(ext, ".exe") or utf16EqlIgnoreCase(ext, ".cmd") or utf16EqlIgnoreCase(ext, ".bat")) {
            end -= 4;
        }
    }
    const base = editor_w[start..end];
    return utf16EqlIgnoreCase(base, "code") or
        utf16EqlIgnoreCase(base, "cursor") or
        utf16EqlIgnoreCase(base, "windsurf") or
        utf16EqlIgnoreCase(base, "codium");
}

fn hasCmdExtension(path_w: []const u16) bool {
    if (path_w.len < 4) return false;
    const ext = path_w[path_w.len - 4 ..];
    return utf16EqlIgnoreCase(ext, ".cmd") or utf16EqlIgnoreCase(ext, ".bat");
}

fn spawnDetached(alloc: std.mem.Allocator, args_w: []const []const u16, hide_console: bool) bool {
    var cmdline: std.ArrayList(u16) = .empty;
    for (args_w, 0..) |arg, i| {
        if (i > 0) cmdline.append(alloc, ' ') catch return false;
        appendQuotedArg(&cmdline, alloc, arg) catch return false;
    }
    cmdline.append(alloc, 0) catch return false;

    var si = STARTUPINFOW{};
    if (hide_console) {
        si.dwFlags = STARTF_USESHOWWINDOW;
        si.wShowWindow = SW_HIDE;
    }
    var pi = PROCESS_INFORMATION{};
    const flags: DWORD = if (hide_console) CREATE_NO_WINDOW else 0;
    const ok = CreateProcessW(null, @ptrCast(cmdline.items.ptr), null, null, 0, flags, null, null, &si, &pi);
    if (ok == 0) return false;
    if (pi.hThread) |ht| _ = CloseHandle(ht);
    if (pi.hProcess) |hp| _ = CloseHandle(hp);
    return true;
}

fn searchOnPath(alloc: std.mem.Allocator, name_w: LPCWSTR, ext_w: ?LPCWSTR) ?[:0]u16 {
    var buf: [32768]u16 = undefined;
    const len = SearchPathW(null, name_w, ext_w, buf.len, &buf, null);
    if (len == 0 or len >= buf.len) return null;
    const out = alloc.allocSentinel(u16, len, 0) catch return null;
    @memcpy(out[0..len], buf[0..len]);
    out[len] = 0;
    return out;
}

fn launchEditor(alloc: std.mem.Allocator, editor_w: [:0]const u16, file_w: []const u16, line_w: ?[]const u16) bool {
    var target_w = file_w;
    const use_g = isCodeLikeEditor(editor_w) and line_w != null;
    if (use_g) {
        const lw = line_w.?;
        var combined = alloc.alloc(u16, file_w.len + 1 + lw.len) catch return false;
        @memcpy(combined[0..file_w.len], file_w);
        combined[file_w.len] = ':';
        @memcpy(combined[file_w.len + 1 ..], lw);
        target_w = combined;
    }

    // Resolve .exe or .cmd on PATH if editor_w isn't already a direct path to a file.
    const invalid_attrs: DWORD = 0xFFFFFFFF;
    var resolved: ?[:0]const u16 = if (GetFileAttributesW(editor_w.ptr) != invalid_attrs) editor_w else null;
    if (resolved == null) {
        const ext_exe = utf8ToUtf16Z(alloc, ".exe") catch return false;
        const ext_cmd = utf8ToUtf16Z(alloc, ".cmd") catch return false;
        resolved = searchOnPath(alloc, editor_w.ptr, ext_exe.ptr) orelse
            searchOnPath(alloc, editor_w.ptr, ext_cmd.ptr) orelse
            searchOnPath(alloc, editor_w.ptr, null);
    }

    if (resolved) |prog| {
        if (hasCmdExtension(prog)) {
            const cmd_exe = utf8ToUtf16Z(alloc, "cmd.exe") catch return false;
            const slash_c = utf8ToUtf16Z(alloc, "/C") catch return false;
            if (use_g) {
                const dash_g = utf8ToUtf16Z(alloc, "-g") catch return false;
                return spawnDetached(alloc, &.{ cmd_exe, slash_c, prog, dash_g, target_w }, true);
            }
            return spawnDetached(alloc, &.{ cmd_exe, slash_c, prog, target_w }, true);
        }
        if (use_g) {
            const dash_g = utf8ToUtf16Z(alloc, "-g") catch return false;
            return spawnDetached(alloc, &.{ prog, dash_g, target_w }, false);
        }
        return spawnDetached(alloc, &.{ prog, target_w }, false);
    }

    // UMBILICAL_EDITOR might contain arguments (e.g. "code --reuse-window"); delegate via cmd.exe /C.
    const cmd_exe = utf8ToUtf16Z(alloc, "cmd.exe") catch return false;
    const slash_c = utf8ToUtf16Z(alloc, "/C") catch return false;
    var shell_cmd: std.ArrayList(u16) = .empty;
    shell_cmd.appendSlice(alloc, editor_w) catch return false;
    if (use_g) {
        shell_cmd.appendSlice(alloc, &.{ ' ', '-', 'g', ' ' }) catch return false;
    } else {
        shell_cmd.append(alloc, ' ') catch return false;
    }
    appendQuotedArg(&shell_cmd, alloc, target_w) catch return false;
    return spawnDetached(alloc, &.{ cmd_exe, slash_c, shell_cmd.items }, true);
}

fn runOpen(alloc: std.mem.Allocator, args: [][*:0]u16) u8 {
    if (args.len == 0) {
        writeStderr("usage: umbilical-native open <file> [line]\n");
        return 1;
    }
    const file_arg = args[0][0..utf16Len(args[0])];
    const file_z = alloc.allocSentinel(u16, file_arg.len, 0) catch return 1;
    @memcpy(file_z[0..file_arg.len], file_arg);
    file_z[file_arg.len] = 0;

    const line_arg: ?[]const u16 = if (args.len >= 2) args[1][0..utf16Len(args[1])] else null;

    // 1. UMBILICAL_EDITOR
    const env_name = utf8ToUtf16Z(alloc, "UMBILICAL_EDITOR") catch return 1;
    const env_len = GetEnvironmentVariableW(env_name.ptr, null, 0);
    if (env_len > 1) {
        const env_buf = alloc.allocSentinel(u16, env_len - 1, 0) catch return 1;
        const wrote = GetEnvironmentVariableW(env_name.ptr, env_buf.ptr, env_len);
        if (wrote > 0) {
            const editor_slice = env_buf[0..wrote];
            const editor_z = alloc.allocSentinel(u16, wrote, 0) catch return 1;
            @memcpy(editor_z[0..wrote], editor_slice);
            editor_z[wrote] = 0;
            if (launchEditor(alloc, editor_z, file_arg, line_arg)) {
                return 0;
            }
            writeStderr("error: UMBILICAL_EDITOR launch failed\n");
            return 1;
        }
    }

    // 2. VS Code on PATH
    const code_w = utf8ToUtf16Z(alloc, "code") catch return 1;
    const ext_exe = utf8ToUtf16Z(alloc, ".exe") catch return 1;
    const ext_cmd = utf8ToUtf16Z(alloc, ".cmd") catch return 1;
    if (searchOnPath(alloc, code_w.ptr, ext_exe.ptr) orelse searchOnPath(alloc, code_w.ptr, ext_cmd.ptr)) |code_path| {
        if (launchEditor(alloc, code_path, file_arg, line_arg)) {
            return 0;
        }
    }

    // 3. OS default via ShellExecuteW
    const verb = utf8ToUtf16Z(alloc, "open") catch return 1;
    const res = ShellExecuteW(null, verb.ptr, file_z.ptr, null, null, SW_SHOWNORMAL);
    if (@intFromPtr(res) <= 32) {
        writeStderr("error: ShellExecuteW failed\n");
        return 1;
    }
    return 0;
}

// ---- resources ------------------------------------------------------------
// `resources <exe> <ico> <version>`: gives `umbilical.exe` its icon and VERSIONINFO (scripts/exe.luau). The
// helper gets its own from umbilical.rc.

fn readEntireFileW(alloc: std.mem.Allocator, path_w: LPCWSTR) ![]u8 {
    const h = CreateFileW(
        path_w,
        GENERIC_READ,
        FILE_SHARE_READ,
        null,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h == INVALID_HANDLE_VALUE) return error.OpenFailed;
    defer _ = CloseHandle(h);

    var out: std.ArrayList(u8) = .empty;
    var tmp: [65536]u8 = undefined;
    while (true) {
        var n: DWORD = 0;
        if (ReadFile(h, &tmp, tmp.len, &n, null) == 0) return error.ReadFailed;
        if (n == 0) break;
        try out.appendSlice(alloc, tmp[0..n]);
    }
    return out.items;
}

fn appendU16LE(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, val: u16) !void {
    var b: [2]u8 = undefined;
    std.mem.writeInt(u16, &b, val, .little);
    try buf.appendSlice(alloc, &b);
}

fn appendU32LE(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, val: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, val, .little);
    try buf.appendSlice(alloc, &b);
}

fn alignBuf4(buf: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
    while (buf.items.len % 4 != 0) {
        try buf.append(alloc, 0);
    }
}

fn appendWideZ(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, wide: []const u16) !void {
    for (wide) |c| {
        try appendU16LE(buf, alloc, c);
    }
    try appendU16LE(buf, alloc, 0);
}

fn beginVerNode(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, value_len: u16, node_type: u16, key_utf8: []const u8) !usize {
    try alignBuf4(buf, alloc);
    const start = buf.items.len;
    try appendU16LE(buf, alloc, 0); // wLength placeholder
    try appendU16LE(buf, alloc, value_len);
    try appendU16LE(buf, alloc, node_type);
    const key_w = try utf8ToUtf16Z(alloc, key_utf8);
    try appendWideZ(buf, alloc, key_w[0..key_w.len]);
    try alignBuf4(buf, alloc);
    return start;
}

fn endVerNode(buf: *std.ArrayList(u8), start: usize) void {
    const len: u16 = @intCast(buf.items.len - start);
    std.mem.writeInt(u16, buf.items[start .. start + 2][0..2], len, .little);
}

fn appendVerString(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, key_utf8: []const u8, val_utf8: []const u8) !void {
    const val_w = try utf8ToUtf16Z(alloc, val_utf8);
    const val_wchars: u16 = @intCast(val_w.len + 1);
    const start = try beginVerNode(buf, alloc, val_wchars, 1, key_utf8);
    try appendWideZ(buf, alloc, val_w[0..val_w.len]);
    endVerNode(buf, start);
}

fn parseVersionQuad(ver_utf8: []const u8) [4]u16 {
    var parts = [4]u16{ 0, 0, 0, 0 };
    var idx: usize = 0;
    var cur: u32 = 0;
    var has_digit = false;
    for (ver_utf8) |c| {
        if (c >= '0' and c <= '9') {
            cur = cur * 10 + (c - '0');
            if (cur > 65535) cur = 65535;
            has_digit = true;
        } else if (c == '.' and idx < 3) {
            parts[idx] = @intCast(cur);
            idx += 1;
            cur = 0;
            has_digit = false;
        } else {
            break;
        }
    }
    if (has_digit and idx < 4) {
        parts[idx] = @intCast(cur);
    }
    return parts;
}

fn buildVersionInfo(alloc: std.mem.Allocator, version_utf8: []const u8) ![]u8 {
    const quad = parseVersionQuad(version_utf8);
    const ver_ms: u32 = (@as(u32, quad[0]) << 16) | @as(u32, quad[1]);
    const ver_ls: u32 = (@as(u32, quad[2]) << 16) | @as(u32, quad[3]);

    var buf: std.ArrayList(u8) = .empty;
    const root_start = try beginVerNode(&buf, alloc, 52, 0, "VS_VERSION_INFO");

    // VS_FIXEDFILEINFO (52 bytes)
    try appendU32LE(&buf, alloc, 0xFEEF04BD); // dwSignature
    try appendU32LE(&buf, alloc, 0x00010000); // dwStrucVersion
    try appendU32LE(&buf, alloc, ver_ms); // dwFileVersionMS
    try appendU32LE(&buf, alloc, ver_ls); // dwFileVersionLS
    try appendU32LE(&buf, alloc, ver_ms); // dwProductVersionMS
    try appendU32LE(&buf, alloc, ver_ls); // dwProductVersionLS
    try appendU32LE(&buf, alloc, 0x0000003F); // dwFileFlagsMask
    try appendU32LE(&buf, alloc, 0); // dwFileFlags
    try appendU32LE(&buf, alloc, 0x00040004); // dwFileOS (VOS_NT_WINDOWS32)
    try appendU32LE(&buf, alloc, 0x00000001); // dwFileType (VFT_APP)
    try appendU32LE(&buf, alloc, 0); // dwFileSubtype
    try appendU32LE(&buf, alloc, 0); // dwFileDateMS
    try appendU32LE(&buf, alloc, 0); // dwFileDateLS

    const sfi_start = try beginVerNode(&buf, alloc, 0, 1, "StringFileInfo");
    const tbl_start = try beginVerNode(&buf, alloc, 0, 1, "040904b0");
    try appendVerString(&buf, alloc, "CompanyName", "Umbilical");
    try appendVerString(&buf, alloc, "FileDescription", "Umbilical");
    try appendVerString(&buf, alloc, "FileVersion", version_utf8);
    try appendVerString(&buf, alloc, "InternalName", "umbilical");
    try appendVerString(&buf, alloc, "OriginalFilename", "umbilical.exe");
    try appendVerString(&buf, alloc, "ProductName", "Umbilical");
    try appendVerString(&buf, alloc, "ProductVersion", version_utf8);
    endVerNode(&buf, tbl_start);
    endVerNode(&buf, sfi_start);

    const vfi_start = try beginVerNode(&buf, alloc, 0, 1, "VarFileInfo");
    const var_start = try beginVerNode(&buf, alloc, 4, 0, "Translation");
    try appendU16LE(&buf, alloc, 0x0409);
    try appendU16LE(&buf, alloc, 0x04B0);
    endVerNode(&buf, var_start);
    endVerNode(&buf, vfi_start);

    endVerNode(&buf, root_start);
    return buf.items;
}

fn runResources(alloc: std.mem.Allocator, args: [][*:0]u16) u8 {
    if (args.len < 3) {
        writeStderr("usage: umbilical-native resources <exe> <ico> <version>\n");
        return 1;
    }

    const exe_w = args[0];
    const ico_w = args[1];
    const version_utf8 = utf16ZToUtf8(alloc, args[2]) catch {
        writeStderr("error: invalid version string\n");
        return 1;
    };
    const ico_bytes = readEntireFileW(alloc, ico_w) catch {
        writeStderr("error: failed to read ico file\n");
        return 1;
    };
    if (ico_bytes.len < 6) {
        writeStderr("error: ico file too small\n");
        return 1;
    }
    const reserved = std.mem.readInt(u16, ico_bytes[0..2], .little);
    const ico_type = std.mem.readInt(u16, ico_bytes[2..4], .little);
    const count = std.mem.readInt(u16, ico_bytes[4..6], .little);
    if (reserved != 0 or ico_type != 1 or count == 0 or ico_bytes.len < 6 + @as(usize, count) * 16) {
        writeStderr("error: invalid ico header\n");
        return 1;
    }

    var grp_buf: std.ArrayList(u8) = .empty;
    grp_buf.appendSlice(alloc, ico_bytes[0..6]) catch return 1;

    // 0: keep any other resource the executable has (a manifest, say).
    const hUpdate = BeginUpdateResourceW(exe_w, 0) orelse {
        writeStderr("error: BeginUpdateResourceW failed\n");
        return 1;
    };

    const rt_icon: RESWSTR = @ptrFromInt(RT_ICON_ID);
    const rt_group_icon: RESWSTR = @ptrFromInt(RT_GROUP_ICON_ID);
    const rt_version: RESWSTR = @ptrFromInt(RT_VERSION_ID);

    var i: usize = 0;
    while (i < count) : (i += 1) {
        const entry_off = 6 + i * 16;
        const entry = ico_bytes[entry_off .. entry_off + 16];
        const img_size = std.mem.readInt(u32, entry[8..12], .little);
        const img_off = std.mem.readInt(u32, entry[12..16], .little);
        if (@as(usize, img_off) + @as(usize, img_size) > ico_bytes.len) {
            writeStderr("error: ico entry out of bounds\n");
            _ = EndUpdateResourceW(hUpdate, 1);
            return 1;
        }
        const icon_id: u16 = @intCast(i + 1);
        grp_buf.appendSlice(alloc, entry[0..12]) catch return 1;
        appendU16LE(&grp_buf, alloc, icon_id) catch return 1;

        const img_slice = ico_bytes[img_off .. img_off + img_size];
        if (UpdateResourceW(hUpdate, rt_icon, @ptrFromInt(icon_id), LANG_EN_US, img_slice.ptr, img_size) == 0) {
            writeStderr("error: UpdateResourceW (RT_ICON) failed\n");
            _ = EndUpdateResourceW(hUpdate, 1);
            return 1;
        }
    }

    if (UpdateResourceW(
        hUpdate,
        rt_group_icon,
        @ptrFromInt(1),
        LANG_EN_US,
        grp_buf.items.ptr,
        @intCast(grp_buf.items.len),
    ) == 0) {
        writeStderr("error: UpdateResourceW (RT_GROUP_ICON) failed\n");
        _ = EndUpdateResourceW(hUpdate, 1);
        return 1;
    }

    const ver_bytes = buildVersionInfo(alloc, version_utf8) catch return 1;
    if (UpdateResourceW(
        hUpdate,
        rt_version,
        @ptrFromInt(1),
        LANG_EN_US,
        ver_bytes.ptr,
        @intCast(ver_bytes.len),
    ) == 0) {
        writeStderr("error: UpdateResourceW (RT_VERSION) failed\n");
        _ = EndUpdateResourceW(hUpdate, 1);
        return 1;
    }

    if (EndUpdateResourceW(hUpdate, 0) == 0) {
        writeStderr("error: EndUpdateResourceW failed\n");
        return 1;
    }

    return 0;
}

// ---- realpath ---------------------------------------------------------------

/// `realpath`: reads paths (UTF-8, one per line) on stdin until it closes, and prints for each the path it really
/// is, with junctions and symbolic links resolved, or an empty line when it cannot be opened. The watcher reports
/// changes under real paths; Umbilical maps them back to the paths its project uses.
fn runRealpath(alloc: std.mem.Allocator) u8 {
    const stdin = GetStdHandle(STD_INPUT_HANDLE);
    // A pipe ends with ERROR_BROKEN_PIPE; a read of 0 bytes from one is a write of 0 bytes (Lune makes them), not
    // the end. A file or NUL ends with a read of 0 bytes.
    const from_pipe = GetFileType(stdin) == FILE_TYPE_PIPE;
    var input: std.ArrayList(u8) = .empty;
    var chunk: [65536]u8 = undefined;
    while (true) {
        var got: DWORD = 0;
        if (ReadFile(stdin, &chunk, chunk.len, &got, null) == 0) break;
        if (got == 0) {
            if (from_pipe) continue;
            break;
        }
        input.appendSlice(alloc, chunk[0..got]) catch return 1;
    }
    var out: std.ArrayList(u8) = .empty;
    var wide: [32768]u16 = undefined;
    var lines = std.mem.splitScalar(u8, input.items, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) {
            if (lines.peek() == null) break; // the newline after the last path
            out.append(alloc, '\n') catch return 1;
            continue;
        }
        resolve: {
            const path_w = utf8ToUtf16Z(alloc, line) catch break :resolve;
            const handle = CreateFileW(
                path_w.ptr,
                0,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                null,
                OPEN_EXISTING,
                FILE_FLAG_BACKUP_SEMANTICS,
                null,
            );
            if (handle == INVALID_HANDLE_VALUE) break :resolve;
            defer _ = CloseHandle(handle);
            const len = GetFinalPathNameByHandleW(handle, &wide, wide.len, 0);
            if (len == 0 or len >= wide.len) break :resolve;
            var final: []const u16 = wide[0..len];
            // `\\?\C:\...` becomes `C:\...`, and `\\?\UNC\server\share\...` becomes `\\server\share\...`.
            const unc = [_]u16{ '\\', '\\', '?', '\\', 'U', 'N', 'C', '\\' };
            const local = [_]u16{ '\\', '\\', '?', '\\' };
            if (std.mem.startsWith(u16, final, &unc)) {
                wide[6] = '\\';
                final = wide[6..len];
            } else if (std.mem.startsWith(u16, final, &local)) {
                final = final[4..];
            }
            const utf8 = utf16SliceToUtf8(alloc, final) catch break :resolve;
            out.appendSlice(alloc, utf8) catch return 1;
        }
        out.append(alloc, '\n') catch return 1;
    }
    writeStdout(out.items);
    return 0;
}

// ---- main -----------------------------------------------------------------

pub fn main() void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var argc: c_int = 0;
    const argv_raw = CommandLineToArgvW(GetCommandLineW(), &argc) orelse {
        ExitProcess(1);
    };
    defer _ = LocalFree(@ptrCast(argv_raw));

    const n: usize = @intCast(argc);
    if (n < 2) {
        writeStderr("usage: umbilical-native <watch|studio|open|realpath|resources> ...\n");
        ExitProcess(1);
    }

    const argv = argv_raw[0..n];
    const cmd_utf8 = utf16ZToUtf8(alloc, argv[1]) catch {
        ExitProcess(1);
    };

    const rest = argv[2..];
    const code: u8 = if (std.mem.eql(u8, cmd_utf8, "watch"))
        runWatch(alloc, rest)
    else if (std.mem.eql(u8, cmd_utf8, "studio"))
        runStudio(alloc, rest)
    else if (std.mem.eql(u8, cmd_utf8, "open"))
        runOpen(alloc, rest)
    else if (std.mem.eql(u8, cmd_utf8, "tray"))
        tray.run(alloc, rest)
    else if (std.mem.eql(u8, cmd_utf8, "resources"))
        runResources(alloc, rest)
    else if (std.mem.eql(u8, cmd_utf8, "realpath"))
        runRealpath(alloc)
    else blk: {
        writeStderr("unknown command (expected watch, studio, open, realpath, or resources)\n");
        break :blk 1;
    };

    ExitProcess(code);
}
