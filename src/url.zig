//! Reads link targets and decides which are safe to emit.

const std = @import("std");
const entity = @import("entity.zig");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");

pub const Target = struct {
    url: []const u8,
    /// The text between the quotes, with its escapes.
    title: ?[]const u8 = null,
};

pub const Prefix = struct {
    target: Target,
    /// Includes the whitespace around the target.
    len: usize,
};

/// Deeper parentheses end the search, which keeps hostile input linear.
const max_parentheses = 32;

/// Reads a target and its optional title, which must be all that `inside` holds.
pub fn readTarget(inside: []const u8) ?Target {
    const prefix = readTargetPrefix(inside) orelse return null;
    return if (prefix.len == inside.len) prefix.target else null;
}

/// Reads a target, its optional title, and the whitespace around them from the start of `source`.
pub fn readTargetPrefix(source: []const u8) ?Prefix {
    const start = skipSpace(source, 0);
    if (start == source.len) return null;

    var target: Target = undefined;
    var end: usize = undefined;
    if (source[start] == '<') {
        const close = scan.find(source, start + 1, "<>\n");
        if (close == source.len or source[close] != '>') return null;
        target = .{ .url = source[start + 1 .. close] };
        end = close + 1;
    } else {
        end = endOfUrl(source, start) orelse return null;
        target = .{ .url = source[start..end] };
    }
    if (target.url.len == 0) return null;
    if (end < source.len and source[end] == ')') return .{ .target = target, .len = end };

    const title_start = skipSpace(source, end);
    if (title_start == end or title_start == source.len) return .{ .target = target, .len = title_start };
    const title_end = endOfTitle(source, title_start) orelse return .{ .target = target, .len = title_start };
    target.title = source[title_start + 1 .. title_end];
    return .{ .target = target, .len = skipSpace(source, title_end + 1) };
}

fn skipSpace(source: []const u8, start: usize) usize {
    return source.len - unicode.trimStart(source[start..]).len;
}

/// Where whitespace or an unmatched parenthesis ends the URL.
fn endOfUrl(source: []const u8, start: usize) ?usize {
    const set = "\\() \t\n";
    var open: usize = 0;
    var index = scan.find(source, start, set);
    while (index < source.len) : (index = scan.find(source, index, set)) {
        switch (source[index]) {
            // An escaped character outside ASCII continues with bytes that are not special.
            '\\' => index += 1,
            '(' => {
                open += 1;
                if (open > max_parentheses) return null;
            },
            ')' => {
                if (open == 0) break;
                open -= 1;
            },
            else => break,
        }
        index += 1;
    }
    return if (open == 0) @min(index, source.len) else null;
}

/// The position of the quote or parenthesis that closes the title at `start`.
fn endOfTitle(source: []const u8, start: usize) ?usize {
    return switch (source[start]) {
        '"' => findUnescaped(source, start + 1, "\\\""),
        '\'' => findUnescaped(source, start + 1, "\\'"),
        '(' => {
            const end = findUnescaped(source, start + 1, "\\()") orelse return null;
            return if (source[end] == ')') end else null;
        },
        else => null,
    };
}

fn findUnescaped(source: []const u8, start: usize, comptime set: []const u8) ?usize {
    var index = start;
    while (index < source.len) : (index += 2) {
        index = scan.find(source, index, set);
        if (index == source.len) return null;
        if (source[index] != '\\') return index;
    }
    return null;
}

pub const Kind = enum { unsafe, relative, web, mail };

pub const Url = struct {
    kind: Kind,
    /// The decoded URL. It is what `kind` describes, so it is what must be emitted.
    text: []const u8,
};

/// Decodes and classifies a URL. The result may point into `buffer`, which must be at least as long
/// as `source` plus the padding that `scan` needs.
pub fn resolve(source: []const u8, buffer: []u8) Url {
    const text = decode(source, buffer);
    if (isHttps(text)) return .{ .kind = .web, .text = text };
    var prefix: [prefix_len]u8 = undefined;
    return .{ .kind = kindOf(normalizedPrefix(text, &prefix)), .text = text };
}

/// Recognizes the most common prefix by a single comparison. Only its letters ignore case.
inline fn isHttps(url: []const u8) bool {
    if (url.len < prefix_len) return false;
    const letters: u64 = comptime std.mem.readInt(u64, "\x20\x20\x20\x20\x20\x00\x00\x00", .little);
    const expected: u64 = comptime std.mem.readInt(u64, "https://", .little);
    return std.mem.readInt(u64, url[0..prefix_len], .little) | letters == expected;
}

/// No accepted prefix is longer than "https://".
const prefix_len = 8;

fn kindOf(prefix: []const u8) Kind {
    const startsWith = std.mem.startsWith;
    if (startsWith(u8, prefix, "https://") or startsWith(u8, prefix, "http://")) return .web;
    if (startsWith(u8, prefix, "mailto:")) return .mail;
    if (startsWith(u8, prefix, "//") or startsWith(u8, prefix, "/\\")) return .unsafe;
    for ([_][]const u8{ "#", "/", "./", "../" }) |start| {
        if (startsWith(u8, prefix, start)) return .relative;
    }
    return .unsafe;
}

/// The start of the URL, lowercased and without the invisible characters that browsers may skip.
fn normalizedPrefix(url: []const u8, prefix: *[prefix_len]u8) []const u8 {
    const start = url[0..@min(url.len, prefix_len)];
    const plain = for (start) |byte| {
        if (!std.ascii.isGraphical(byte)) break false;
    } else true;
    if (plain) return std.ascii.lowerString(prefix, start);

    var rest = url;
    var len: usize = 0;
    while (rest.len > 0 and len < prefix_len) {
        const char = unicode.first(rest);
        rest = rest[char.len..];
        if (unicode.isHidden(char.code)) continue;
        // No accepted prefix contains a character outside ASCII.
        prefix[len] = if (char.len == 1) std.ascii.toLower(@intCast(char.code)) else 0;
        len += 1;
    }
    return prefix[0..len];
}

/// Decodes numeric references and "&amp;" once. Other names stay literal text, so none of them can
/// turn into a character that was not classified. A reference is never shorter than its character.
fn decode(source: []const u8, buffer: []u8) []const u8 {
    var index = scan.find(source, 0, "&");
    if (index == source.len) return source;
    @memcpy(buffer[0..index], source[0..index]);
    var len = index;
    while (index < source.len) {
        if (source[index] == '&') {
            if (decodeReference(source[index..])) |reference| {
                len += std.unicode.utf8Encode(reference.code.?, buffer[len..]) catch unreachable;
                index += reference.len;
                continue;
            }
        }
        buffer[len] = source[index];
        len += 1;
        index += 1;
    }
    return buffer[0..len];
}

fn decodeReference(source: []const u8) ?entity.Entity {
    if (std.mem.startsWith(u8, source, "&amp;")) return .{ .code = '&', .len = "&amp;".len };
    const reference = entity.read(source) orelse return null;
    return if (reference.code == null) null else reference;
}
