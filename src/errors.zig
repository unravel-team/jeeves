// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

/// Zig error tags are internal identifiers, not operating-system diagnostics.
pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "no such file or directory",
        error.AccessDenied, error.PermissionDenied => "permission denied",
        error.NotDir => "not a directory",
        error.IsDir => "is a directory",
        error.PathAlreadyExists => "file exists",
        error.NameTooLong => "file name too long",
        error.SymLinkLoop => "too many levels of symbolic links",
        error.NoSpaceLeft => "no space left on device",
        error.ReadOnlyFileSystem => "read-only file system",
        error.FileBusy => "resource busy",
        error.ProcessFdQuotaExceeded => "too many open files",
        error.SystemFdQuotaExceeded => "too many open files in system",
        error.OutOfMemory, error.SystemResources => "cannot allocate memory",
        error.InputOutput => "input/output error",
        error.BrokenPipe => "broken pipe",
        error.ConnectionRefused => "connection refused",
        error.ConnectionResetByPeer => "connection reset by peer",
        error.Timeout => "context deadline exceeded",
        error.InvalidCharacter, error.SyntaxError, error.UnexpectedToken, error.UnexpectedEndOfInput, error.DuplicateField, error.MissingField, error.UnknownField, error.InvalidNumber => "invalid JSON",
        error.StdoutStreamTooLong, error.StderrStreamTooLong, error.StreamTooLong => "output exceeds the size limit",
        error.InvalidExe => "exec format error",
        error.AppendFlagsFailed => "cannot enable append mode",
        error.Canceled => "operation canceled",
        error.InvalidTimestamp, error.InvalidTime => "time value out of range",
        error.HostnameFailed => "cannot determine hostname",
        error.DetachFailed => "cannot detach process",
        error.OversizedResponse => "response exceeds the size limit",
        error.InvalidTemplate, error.MissingTemplateField => "invalid prompt template",
        else => "operation failed",
    };
}

pub fn path(a: std.mem.Allocator, operation: []const u8, name: []const u8, err: anyerror) ![]const u8 {
    return std.fmt.allocPrint(a, "{s} {s}: {s}", .{ operation, name, reason(err) });
}
