//! Character references such as "&copy;" and "&#169;".

const std = @import("std");

pub const Entity = struct {
    /// Null for a named reference, which is left for the browser to decode.
    code: ?u21,
    len: usize,
};

const max_name_len = 32;
const replacement = 0xfffd;

/// Reads the reference at the start of `source`, which begins with "&".
pub fn read(source: []const u8) ?Entity {
    if (source.len > 1 and source[1] == '#') return readNumeric(source);
    var end: usize = 1;
    while (end < source.len and end <= max_name_len and std.ascii.isAlphanumeric(source[end])) end += 1;
    if (end < 3 or !std.ascii.isAlphabetic(source[1])) return null;
    if (end == source.len or source[end] != ';') return null;
    return .{ .code = null, .len = end + 1 };
}

/// Whether `source` starts with a named reference, which is copied as it is.
pub fn isNamed(source: []const u8) bool {
    const entity = read(source) orelse return false;
    return entity.code == null;
}

fn readNumeric(source: []const u8) ?Entity {
    const hexadecimal = source.len > 2 and source[2] | 0x20 == 'x';
    const base: u8 = if (hexadecimal) 16 else 10;
    const start: usize = if (hexadecimal) 3 else 2;

    var end = start;
    var code: u32 = 0;
    while (end < source.len) : (end += 1) {
        const byte = source[end];
        const digit = switch (byte) {
            '0'...'9' => byte - '0',
            'a'...'f', 'A'...'F' => if (hexadecimal) (byte | 0x20) - 'a' + 10 else break,
            else => break,
        };
        code = @min(code * base + digit, std.math.maxInt(u21));
    }
    if (end == start or end == source.len or source[end] != ';') return null;
    return .{ .code = if (isAllowed(code)) @intCast(code) else replacement, .len = end + 1 };
}

/// Rejects what is not a character, and the controls that XML, and so a feed, cannot contain.
fn isAllowed(code: u32) bool {
    return switch (code) {
        '\t', '\n' => true,
        0...0x08, 0x0b...0x1f, 0xd800...0xdfff, 0xfdd0...0xfdef => false,
        else => code <= 0x10ffff and code & 0xfffe != 0xfffe,
    };
}
