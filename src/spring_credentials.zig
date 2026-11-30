// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const spring = @import("spring_clean.zig");
const Runtime = @import("runtime.zig").Runtime;
pub const Location = struct {
    file: []const u8,
    line: usize,
    session_id: ?[]const u8 = null,
    timestamp: ?[]const u8 = null,
    in_repository: bool = false,
    json_path: ?[]const u8 = null,
    repository_status: []const u8 = "outside_repository",
    repository_exposure: bool = false,
    pub fn jsonStringify(v: Location, j: *std.json.Stringify) !void {
        try j.beginObject();
        inline for (@typeInfo(Location).@"struct".field_names) |name| {
            const x = @field(v, name);
            const omit = if (@typeInfo(@TypeOf(x)) == .optional) x == null else false;
            if (!omit) {
                try j.objectField(name);
                try j.write(x);
            }
        }
        try j.endObject();
    }
};
pub const Finding = struct {
    type: []const u8,
    provider_guess: []const u8 = "unknown",
    variable_names: ?[][]const u8 = null,
    fingerprint: []const u8,
    count: usize = 0,
    first_seen: ?[]const u8 = null,
    last_seen: ?[]const u8 = null,
    locations: std.array_list.Managed(Location),
    seen: std.StringHashMap(void),
    pub fn jsonStringify(v: Finding, j: *std.json.Stringify) !void {
        try j.beginObject();
        inline for (.{ "type", "provider_guess", "variable_names", "fingerprint", "count", "first_seen", "last_seen" }) |name| {
            const x = @field(v, name);
            const omit = if (@typeInfo(@TypeOf(x)) == .optional) x == null else false;
            if (!omit) {
                try j.objectField(name);
                try j.write(x);
            }
        }
        try j.objectField("locations");
        try j.write(v.locations.items);
        try j.endObject();
    }
};
const Match = struct { start: usize, end: usize, kind: []const u8, variable: []const u8 = "", name_start: usize = 0, name_end: usize = 0 };
fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}
fn chars(c: u8, mode: enum { upper, alnum, underscore, dash, url }) bool {
    return switch (mode) {
        .upper => std.ascii.isUpper(c) or std.ascii.isDigit(c),
        .alnum => std.ascii.isAlphanumeric(c),
        .underscore => word(c),
        .dash => word(c) or c == '-',
        .url => std.mem.indexOfScalar(u8, " \t\r\n\x0c@/\"'\\", c) == null,
    };
}
fn nameHint(text: []const u8) bool {
    for (text, 0..) |c, pos| {
        const hint: []const u8 = switch (std.ascii.toLower(c)) {
            'k' => "key",
            't' => "token",
            's' => "secret",
            'p' => "password",
            else => continue,
        };
        if (std.ascii.startsWithIgnoreCase(text[pos..], hint)) return true;
    }
    return false;
}
fn matches(r: *Runtime, text: []const u8, precision: bool) ![]Match {
    var result: std.array_list.Managed(Match) = .init(r.a);
    var search: usize = 0;
    while (std.mem.indexOfPos(u8, text, search, "://")) |scheme_end| {
        search = scheme_end + 3;
        var start = scheme_end;
        while (start > 0 and (std.ascii.isAlphanumeric(text[start - 1]) or std.mem.indexOfScalar(u8, "+.-", text[start - 1]) != null)) : (start -= 1) {}
        while (start < scheme_end and !std.ascii.isAlphabetic(text[start])) : (start += 1) {}
        if (start == scheme_end) continue;
        var at = search;
        while (at < text.len and std.mem.indexOfScalar(u8, " \t\r\n\x0c/:@", text[at]) == null) : (at += 1) {}
        if (at == search or at == text.len or text[at] != ':') continue;
        const password = at + 1;
        at = password;
        while (at < text.len and chars(text[at], .url)) : (at += 1) {}
        if (at > password and at < text.len and text[at] == '@') try result.append(.{ .start = password, .end = at, .kind = "url_password" });
    }
    const P = struct { prefix: []const u8, kind: []const u8, min: usize, fixed: bool = false, mode: enum { upper, alnum, underscore, dash, hyphen } = .alnum };
    const patterns = [_]P{
        .{ .prefix = "AKIA", .kind = "aws_access_key", .min = 16, .fixed = true, .mode = .upper }, .{ .prefix = "ASIA", .kind = "aws_access_key", .min = 16, .fixed = true, .mode = .upper },
        .{ .prefix = "ghp_", .kind = "github_token", .min = 20 },                                  .{ .prefix = "gho_", .kind = "github_token", .min = 20 },
        .{ .prefix = "ghu_", .kind = "github_token", .min = 20 },                                  .{ .prefix = "ghs_", .kind = "github_token", .min = 20 },
        .{ .prefix = "ghr_", .kind = "github_token", .min = 20 },                                  .{ .prefix = "github_pat_", .kind = "github_token", .min = 22, .mode = .underscore },
        .{ .prefix = "glpat-", .kind = "gitlab_token", .min = 20, .mode = .dash },                 .{ .prefix = "xoxb-", .kind = "slack_token", .min = 16, .mode = .hyphen },
        .{ .prefix = "xoxa-", .kind = "slack_token", .min = 16, .mode = .hyphen },                 .{ .prefix = "xoxp-", .kind = "slack_token", .min = 16, .mode = .hyphen },
        .{ .prefix = "xoxr-", .kind = "slack_token", .min = 16, .mode = .hyphen },                 .{ .prefix = "xoxs-", .kind = "slack_token", .min = 16, .mode = .hyphen },
        .{ .prefix = "sk_live_", .kind = "stripe_key", .min = 16 },                                .{ .prefix = "sk_test_", .kind = "stripe_key", .min = 16 },
        .{ .prefix = "rk_live_", .kind = "stripe_key", .min = 16 },                                .{ .prefix = "rk_test_", .kind = "stripe_key", .min = 16 },
        .{ .prefix = "pk_live_", .kind = "stripe_key", .min = 16 },                                .{ .prefix = "pk_test_", .kind = "stripe_key", .min = 16 },
        .{ .prefix = "sk-", .kind = "api_key", .min = 16, .mode = .dash },                         .{ .prefix = "AIza", .kind = "api_key", .min = 30, .mode = .dash },
        .{ .prefix = "gsk_", .kind = "api_key", .min = 20 },                                       .{ .prefix = "hf_", .kind = "api_key", .min = 20 },
    };
    var any_hint = std.mem.indexOf(u8, text, "eyJ") != null or std.mem.indexOf(u8, text, "-----BEGIN ") != null;
    for (patterns) |p| if (std.mem.indexOf(u8, text, p.prefix) != null) {
        any_hint = true;
        break;
    };
    const named_hint = (!precision or std.mem.indexOfAny(u8, text, "=:") != null or std.mem.indexOf(u8, text, "--") != null) and nameHint(text);
    if (!any_hint and !named_hint) return result.items;
    var private_end: usize = 0;
    var pos: usize = 0;
    while (pos < text.len) : (pos += 1) {
        if (pos > 0 and word(text[pos - 1]) and !std.mem.startsWith(u8, text[pos..], "-----BEGIN ")) continue;
        for (patterns) |p| {
            if (!std.mem.startsWith(u8, text[pos..], p.prefix)) continue;
            var end = pos + p.prefix.len;
            while (end < text.len and switch (p.mode) {
                .upper => std.ascii.isUpper(text[end]) or std.ascii.isDigit(text[end]),
                .alnum => std.ascii.isAlphanumeric(text[end]),
                .underscore => word(text[end]),
                .dash => word(text[end]) or text[end] == '-',
                .hyphen => std.ascii.isAlphanumeric(text[end]) or text[end] == '-',
            }) : (end += 1) {}
            while (end > pos + p.prefix.len and !word(text[end - 1])) : (end -= 1) {}
            if (end < text.len and word(text[end])) continue;
            if (end - pos - p.prefix.len >= p.min and (!p.fixed or end - pos - p.prefix.len == p.min)) try result.append(.{ .start = pos, .end = end, .kind = p.kind });
        }
        if (std.mem.startsWith(u8, text[pos..], "eyJ")) {
            var end = pos;
            var valid = true;
            for (0..3) |n| {
                const start = end;
                while (end < text.len and (word(text[end]) or text[end] == '-')) : (end += 1) {}
                if (end - start < (if (n == 0) @as(usize, 11) else 8)) valid = false;
                if (n < 2) {
                    if (end >= text.len or text[end] != '.') {
                        valid = false;
                        break;
                    }
                    end += 1;
                }
            }
            while (end > pos and !word(text[end - 1])) : (end -= 1) {}
            if (valid) {
                const last = std.mem.lastIndexOfScalar(u8, text[pos..end], '.') orelse 0;
                if (end - pos - last - 1 >= 8) try result.append(.{ .start = pos, .end = end, .kind = "jwt" });
            }
        }
        if (pos >= private_end) if (@import("private_key.zig").endAt(text, pos)) |end| {
            try result.append(.{ .start = pos, .end = end, .kind = "private_key" });
            private_end = end;
        };
        if (!named_hint or !(std.ascii.isAlphabetic(text[pos]) or text[pos] == '_')) continue;
        var end = pos + 1;
        while (end < text.len and (word(text[end]) or text[end] == '-')) : (end += 1) {}
        const name = text[pos..end];
        if (!(std.ascii.endsWithIgnoreCase(name, "key") or std.ascii.endsWithIgnoreCase(name, "token") or std.ascii.endsWithIgnoreCase(name, "secret") or std.ascii.endsWithIgnoreCase(name, "password"))) continue;
        var at = end;
        if (at < text.len and (text[at] == '"' or text[at] == '\'')) at += 1;
        const before_space = at;
        while (at < text.len and (text[at] == ' ' or text[at] == '\t')) : (at += 1) {}
        if (at < text.len and (text[at] == '=' or text[at] == ':')) {
            at += 1;
            while (at < text.len and (text[at] == ' ' or text[at] == '\t')) : (at += 1) {}
        } else if (at == before_space) continue;
        if (at < text.len and (text[at] == '"' or text[at] == '\'')) at += 1;
        const start = at;
        while (at < text.len and std.mem.indexOfScalar(u8, " \t\r\n\x0c\"'<>;,}\\", text[at]) == null) : (at += 1) {}
        if (at - start >= 8) try result.append(.{ .start = start, .end = at, .kind = "named_secret", .variable = name, .name_start = pos, .name_end = end });
    }
    return result.items;
}
pub fn placeholder(r: *Runtime, value: []const u8) !bool {
    const lower = try std.ascii.allocLowerString(r.a, value);
    for ([_][]const u8{ "example", "placeholder", "changeme", "redacted", "your_", "your-", "dummy", "${", "{{", "<token>", "not-a-real" }) |p| if (std.mem.indexOf(u8, lower, p) != null) {
        return true;
    };
    return std.mem.trim(u8, lower, "x*._-0123456789").len == 0 or std.mem.eql(u8, lower, "password") or std.mem.eql(u8, lower, "undefined");
}
fn variable(r: *Runtime, name_: []const u8) !bool {
    const name = try std.ascii.allocLowerString(r.a, name_);
    std.mem.replaceScalar(u8, name, '-', '_');
    if (name.len == 0 or !std.ascii.isAlphabetic(name[0])) return false;
    for (name) |c| if (!word(c)) return false;
    var valid = false;
    for ([_][]const u8{ "api_key", "apikey", "secret", "token", "password", "client_secret" }) |n| {
        if (std.mem.eql(u8, name, n)) valid = true;
    }
    for ([_][]const u8{ "_key", "_token", "_secret", "_password" }) |suffix| {
        if (std.mem.endsWith(u8, name, suffix) and name.len > suffix.len) valid = true;
    }
    if (!valid) return false;
    for ([_][]const u8{ "path", "by", "last", "child", "prev", "primary", "fake", "example", "test", "dummy", "idempotency", "source", "notice", "cache", "partition", "routing", "dedup", "correlation", "lookup", "storage", "sort" }) |n| if (std.mem.indexOf(u8, name, n) != null) {
        return false;
    };
    return true;
}
fn codeIdentifier(value: []const u8) bool {
    // Camel case requires at least two words; digits are allowed only at the end.
    var pos: usize = 0;
    if (pos < value.len and std.ascii.isUpper(value[pos])) pos += 1;
    const first = pos;
    while (pos < value.len and std.ascii.isLower(value[pos])) : (pos += 1) {}
    var words: usize = 0;
    if (pos > first) {
        while (pos < value.len and std.ascii.isUpper(value[pos])) {
            pos += 1;
            const start = pos;
            while (pos < value.len and std.ascii.isLower(value[pos])) : (pos += 1) {}
            if (pos == start) {
                words = 0;
                break;
            }
            words += 1;
        }
        while (pos < value.len and std.ascii.isDigit(value[pos])) : (pos += 1) {}
        if (words > 0 and pos == value.len) return true;
    }
    for ([_]bool{ false, true }) |upper| {
        if (value.len == 0 or !(if (upper) std.ascii.isUpper(value[0]) else std.ascii.isLower(value[0]))) continue;
        pos = 1;
        var separators: usize = 0;
        while (pos < value.len) {
            if (value[pos] == '_') {
                separators += 1;
                pos += 1;
                if (pos == value.len or value[pos] == '_') break;
            }
            if (!(std.ascii.isDigit(value[pos]) or (if (upper) std.ascii.isUpper(value[pos]) else std.ascii.isLower(value[pos])))) break;
            pos += 1;
        }
        if (separators > 0 and pos == value.len and value[value.len - 1] != '_') return true;
    }
    return false;
}
pub fn named(s: *spring.Scan, name: []const u8, value: []const u8) !bool {
    if (value.len > 4096 or !try variable(s.i.r, name)) return false;
    const hash = hashValue(value);
    if (s.secrets.get(&hash)) |known| if (!std.mem.eql(u8, known.type, "named_secret")) return true;
    if (value.len < 16 or try placeholder(s.i.r, value) or std.mem.indexOfAny(u8, value, "/\\.(){}[]<>:;,$` \t\r\n") != null) return false;
    var lower = false;
    var upper = false;
    var digit = false;
    var symbol = false;
    var hex = true;
    var counts: [256]usize = @splat(0);
    for (value) |c| {
        counts[c] += 1;
        if (std.ascii.isLower(c)) lower = true else if (std.ascii.isUpper(c)) upper = true else if (std.ascii.isDigit(c)) digit = true else symbol = true;
        if (!std.ascii.isHex(c)) hex = false;
    }
    if (codeIdentifier(value)) return false;
    var common_hash = false;
    for ([_]usize{ 32, 40, 56, 64, 96, 128 }) |n| {
        if (hex and value.len == n) common_hash = true;
    }
    const normalized = try std.ascii.allocLowerString(s.i.r.a, name);
    const hex_secret = common_hash and (std.mem.indexOf(u8, normalized, "secret") != null or std.mem.indexOf(u8, normalized, "token") != null);
    const classes = @as(u8, @intFromBool(lower)) + @as(u8, @intFromBool(upper)) + @as(u8, @intFromBool(digit)) + @as(u8, @intFromBool(symbol));
    if ((common_hash and !hex_secret) or (classes < 3 and !hex_secret)) return false;
    var entropy: f64 = 0;
    for (counts) |count| {
        if (count == 0) continue;
        const p = @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(value.len));
        entropy -= p * @log2(p);
    }
    return entropy >= 3.5;
}
fn setting(text: []const u8, m: Match) bool {
    const prefix = std.mem.trim(u8, text[(if (std.mem.lastIndexOfScalar(u8, text[0..m.name_start], '\n')) |at| at + 1 else 0)..m.name_start], " \r\t");
    const after = std.mem.trimStart(u8, text[m.name_end..m.start], "\"' \t");
    if (std.mem.endsWith(u8, prefix, "--")) return true;
    if (std.mem.startsWith(u8, after, ":")) {
        if (prefix.len == 0 or std.mem.eql(u8, prefix, "-")) return true;
        if (std.mem.endsWith(u8, prefix, "\"") or std.mem.endsWith(u8, prefix, "'")) {
            const before = std.mem.trim(u8, prefix[0 .. prefix.len - 1], " \t");
            return before.len == 0 or std.mem.endsWith(u8, before, "{") or std.mem.endsWith(u8, before, ",");
        }
    }
    if (!std.mem.startsWith(u8, after, "=") or !(prefix.len == 0 or std.mem.eql(u8, prefix, "export"))) return false;
    for (m.variable) |c| if (std.ascii.isLower(c)) return false;
    return true;
}
fn hashValue(value: []const u8) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(value, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}
fn provider(kind: []const u8, value: []const u8, name: []const u8, r: *Runtime) ![]const u8 {
    for ([_][]const u8{ "aws_access_key", "github_token", "gitlab_token", "slack_token", "stripe_key" }, [_][]const u8{ "AWS", "GitHub", "GitLab", "Slack", "Stripe" }) |k, p| {
        if (std.mem.eql(u8, kind, k)) return p;
    }
    if (std.mem.eql(u8, kind, "api_key")) for ([_][]const u8{ "sk-ant-", "sk-", "AIza", "gsk_", "hf_" }, [_][]const u8{ "Anthropic", "OpenAI", "Google", "Groq", "Hugging Face" }) |prefix, p| {
        if (std.mem.startsWith(u8, value, prefix)) return p;
    };
    const upper = try std.ascii.allocUpperString(r.a, name);
    for ([_][]const u8{ "GITHUB_", "GH_", "GITLAB_", "AWS_", "SLACK_", "STRIPE_", "OPENAI_", "ANTHROPIC_", "GOOGLE_", "GEMINI_", "GROQ_", "HF_" }, [_][]const u8{ "GitHub", "GitHub", "GitLab", "AWS", "Slack", "Stripe", "OpenAI", "Anthropic", "Google", "Google", "Groq", "Hugging Face" }) |prefix, p| {
        if (std.mem.startsWith(u8, upper, prefix)) return p;
    }
    return "unknown";
}
pub fn add(s: *spring.Scan, kind: []const u8, value: []const u8, variable_: []const u8, loc: Location) !void {
    const r = s.i.r;
    const hash = hashValue(value);
    const entry = try s.secrets.getOrPut(try r.a.dupe(u8, &hash));
    if (!entry.found_existing) {
        const f = try r.a.create(Finding);
        f.* = .{ .type = kind, .fingerprint = try r.a.dupe(u8, hash[0..16]), .locations = .init(r.a), .seen = .init(r.a) };
        entry.value_ptr.* = f;
    }
    const f = entry.value_ptr.*;
    if (std.mem.eql(u8, kind, "named_secret") and variable_.len > 0 and variable_.len <= 128) {
        var safe_name = true;
        if (value.len >= 6) for (0..value.len - 5) |n| {
            if (std.mem.indexOf(u8, variable_, value[n .. n + 6]) != null) safe_name = false;
        };
        if (safe_name) {
            var names: std.array_list.Managed([]const u8) = .init(r.a);
            try names.appendSlice(f.variable_names orelse &.{});
            var found = false;
            for (names.items) |n| {
                if (std.mem.eql(u8, n, variable_)) found = true;
            }
            if (!found) try names.append(try r.a.dupe(u8, variable_));
            f.variable_names = names.items;
        }
    }
    if (std.mem.eql(u8, f.provider_guess, "unknown")) f.provider_guess = try provider(kind, value, variable_, r);
    const key = try std.fmt.allocPrint(r.a, "{s}:{d}:{s}", .{ loc.file, loc.line, loc.json_path orelse "" });
    if (f.seen.contains(key)) return;
    try f.seen.put(key, {});
    f.count += 1;
    if (loc.timestamp) |stamp| if (stamp.len > 0) {
        if (f.first_seen == null or std.mem.lessThan(u8, stamp, f.first_seen.?)) f.first_seen = try r.a.dupe(u8, stamp);
        if (f.last_seen == null or std.mem.lessThan(u8, f.last_seen.?, stamp)) f.last_seen = try r.a.dupe(u8, stamp);
    };
    if (f.locations.items.len < 5) {
        var owned = loc;
        owned.file = try r.a.dupe(u8, loc.file);
        if (loc.json_path) |p| owned.json_path = try r.a.dupe(u8, p);
        if (loc.timestamp) |p| owned.timestamp = try r.a.dupe(u8, p);
        if (loc.session_id) |p| owned.session_id = try r.a.dupe(u8, p);
        try f.locations.append(owned);
    }
}
pub fn find(s: *spring.Scan, text: []const u8, loc: Location) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var temporary = s.i.r.*;
    temporary.a = arena.allocator();
    const ms = try matches(&temporary, text, true);
    std.mem.sort(Match, ms, {}, struct {
        fn rank(kind: []const u8) usize {
            for ([_][]const u8{ "aws_access_key", "github_token", "gitlab_token", "slack_token", "stripe_key", "api_key", "jwt", "private_key", "url_password", "named_secret" }, 0..) |name, index| {
                if (std.mem.eql(u8, name, kind)) return index;
            }
            unreachable;
        }
        fn less(_: void, a: Match, b: Match) bool {
            const ar = rank(a.kind);
            const br = rank(b.kind);
            return if (ar == br) a.start < b.start else ar < br;
        }
    }.less);
    var previous: ?Match = null;
    for (ms) |m| {
        if (previous) |p| if (std.mem.eql(u8, p.kind, m.kind) and m.start < p.end) continue;
        previous = m;
        const value = text[m.start..m.end];
        if (std.mem.eql(u8, m.kind, "named_secret")) {
            if (std.ascii.eqlIgnoreCase(m.variable, "token") and (!std.mem.eql(u8, m.variable, "TOKEN") or text[m.name_end] != '=')) continue;
            if (!setting(text, m) or !try named(s, m.variable, value)) continue;
        }
        if (try placeholder(&temporary, value)) continue;
        try add(s, m.kind, value, m.variable, loc);
    }
}
pub fn safe(r: *Runtime, input: []const u8) ![]const u8 {
    const ms = try matches(r, input, false);
    std.mem.sort(Match, ms, {}, struct {
        fn less(_: void, a: Match, b: Match) bool {
            return if (a.start == b.start) a.end > b.end else a.start < b.start;
        }
    }.less);
    var out: std.Io.Writer.Allocating = .init(r.a);
    var pos: usize = 0;
    for (ms) |m| {
        if (m.start < pos) continue;
        try out.writer.writeAll(input[pos..m.start]);
        try out.writer.writeAll("[REDACTED]");
        pos = m.end;
    }
    try out.writer.writeAll(input[pos..]);
    return out.written();
}
pub fn rows(s: *spring.Scan) ![]Finding {
    var result: std.array_list.Managed(Finding) = .init(s.i.r.a);
    var it = s.secrets.valueIterator();
    while (it.next()) |f| {
        if (f.*.variable_names) |names| std.mem.sort([]const u8, names, {}, spring.vcs.less);
        try result.append(f.*.*);
    }
    std.mem.sort(Finding, result.items, {}, struct {
        fn less(_: void, a: Finding, b: Finding) bool {
            return std.mem.lessThan(u8, a.fingerprint, b.fingerprint);
        }
    }.less);
    return result.items;
}
