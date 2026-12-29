//! Decides which link targets are safe to emit.

const std = @import("std");
const unicode = @import("unicode.zig");

pub const Kind = enum { unsafe, relative, web, mail };

/// No accepted prefix is longer than "https://".
const prefix_len = 8;

/// Classifies a trimmed URL by what remains once it is decoded, lowercased, and stripped of
/// invisible characters. `buffer` must be at least as long as `url`.
pub fn classify(url: []const u8, buffer: []u8) Kind {
    var prefix: [prefix_len]u8 = undefined;
    return kindOf(normalizedPrefix(url, buffer, &prefix));
}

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

fn normalizedPrefix(url: []const u8, buffer: []u8, prefix: *[prefix_len]u8) []const u8 {
    const start = url[0..@min(url.len, prefix_len)];
    const plain = for (start) |byte| {
        if (byte == '&' or !std.ascii.isGraphical(byte)) break false;
    } else true;
    if (plain) return std.ascii.lowerString(prefix, start);

    var rest = decodeReferences(url, buffer);
    var len: usize = 0;
    while (rest.len > 0 and len < prefix_len) {
        const colon = "&colon;";
        if (std.ascii.startsWithIgnoreCase(rest, colon)) {
            prefix[len] = ':';
            len += 1;
            rest = rest[colon.len..];
            continue;
        }
        const char = unicode.first(rest);
        rest = rest[char.len..];
        if (unicode.isHidden(char.code)) continue;
        // No accepted prefix contains a character outside ASCII.
        prefix[len] = if (char.len == 1) std.ascii.toLower(@intCast(char.code)) else 0;
        len += 1;
    }
    return prefix[0..len];
}

/// Replaces numeric character references. A reference is never shorter than its character.
/// Surrogates are not characters, so a URL that refers to one decodes to nothing.
fn decodeReferences(url: []const u8, buffer: []u8) []const u8 {
    var index: usize = 0;
    var len: usize = 0;
    while (index < url.len) {
        const reference = readReference(url[index..]) orelse {
            buffer[len] = url[index];
            index += 1;
            len += 1;
            continue;
        };
        index += reference.len;
        if (reference.code) |code| {
            if (std.unicode.isSurrogateCodepoint(code)) return "";
            len += std.unicode.utf8Encode(code, buffer[len..]) catch unreachable;
        }
    }
    return buffer[0..len];
}

const Reference = struct {
    /// Null when the number is beyond the Unicode range.
    code: ?u21,
    len: usize,
};

fn readReference(source: []const u8) ?Reference {
    if (!std.mem.startsWith(u8, source, "&#")) return null;
    const hexadecimal = source.len > 2 and source[2] | 0x20 == 'x';
    const base: u8 = if (hexadecimal) 16 else 10;
    const start: usize = if (hexadecimal) 3 else 2;

    var end = start;
    var code: u32 = 0;
    while (end < source.len) : (end += 1) {
        const digit = std.fmt.charToDigit(source[end], base) catch break;
        code = @min(code * base + digit, std.math.maxInt(u21) + 1);
    }
    if (end == start) return null;
    if (end < source.len and source[end] == ';') end += 1;
    return .{ .code = if (code <= 0x10ffff) @intCast(code) else null, .len = end };
}
