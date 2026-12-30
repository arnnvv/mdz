//! The HTML being written. All untrusted text goes through `text`, `prose`, or their
//! counterparts for attributes.

const std = @import("std");
const entities = @import("entity.zig");
const memory = @import("memory.zig");
const scan = @import("scan.zig");

const Output = @This();

buffer: []u8 = &.{},
len: usize = 0,

/// Appends trusted markup. Inlining turns the copy of a constant into plain stores.
pub inline fn markup(out: *Output, bytes: []const u8) void {
    out.reserve(bytes.len);
    @memcpy(out.buffer[out.len..][0..bytes.len], bytes);
    out.len += bytes.len;
}

/// Appends untrusted text as element content.
pub fn text(out: *Output, source: []const u8) void {
    out.escape(source, "&<>", .literal);
}

/// Appends untrusted text in which character references keep their meaning.
pub fn prose(out: *Output, source: []const u8) void {
    out.escape(source, "&<>", .decoded);
}

/// Appends untrusted text as a double-quoted attribute value.
pub fn attribute(out: *Output, source: []const u8) void {
    out.escape(source, attribute_set, .literal);
}

/// Like `attribute`, but character references keep their meaning.
pub fn proseAttribute(out: *Output, source: []const u8) void {
    out.escape(source, attribute_set, .decoded);
}

/// Appends an untrusted link title, in which a backslash escapes punctuation, as an attribute value.
pub fn title(out: *Output, source: []const u8) void {
    var index: usize = 0;
    while (true) {
        const slash = scan.find(source, index, "\\");
        out.proseAttribute(source[index..slash]);
        if (slash == source.len) return;
        index = slash + 1;
        const escapes = index < source.len and
            std.ascii.isGraphical(source[index]) and !std.ascii.isAlphanumeric(source[index]);
        if (escapes) {
            out.attribute(source[index..][0..1]);
            index += 1;
        } else {
            out.markup("\\");
        }
    }
}

pub fn number(out: *Output, value: usize) void {
    if (value >= 10) out.number(value / 10);
    out.markup(&.{'0' + @as(u8, @intCast(value % 10))});
}

const attribute_set = "&<>\"'";

fn escape(
    out: *Output,
    source: []const u8,
    comptime set: []const u8,
    comptime references: enum { literal, decoded },
) void {
    var index: usize = 0;
    while (index < source.len) {
        index = out.copyUntil(source, index, set);
        if (index == source.len) return;
        if (references == .decoded and source[index] == '&') {
            index += out.reference(source[index..]);
        } else {
            out.entity(source[index]);
            index += 1;
        }
    }
}

/// Appends the character reference at the start of `source`, or an escaped "&" if there is none.
/// Returns the length of what it replaces.
pub fn reference(out: *Output, source: []const u8) usize {
    const found = entities.read(source) orelse {
        out.entity('&');
        return 1;
    };
    if (found.code) |code| {
        switch (code) {
            '&', '<', '>', '"', '\'' => out.entity(@intCast(code)),
            else => {
                out.reserve(4);
                out.len += std.unicode.utf8Encode(code, out.buffer[out.len..][0..4]) catch unreachable;
            },
        }
    } else {
        // Only letters, digits, and the delimiters of the reference.
        out.markup(source[0..found.len]);
    }
    return found.len;
}

/// Appends the id of a heading whose text is ASCII, or nothing and returns false if it is not.
pub fn asciiId(out: *Output, source: []const u8) bool {
    out.reserve(source.len);
    const target = out.buffer[out.len..][0..source.len];
    var len: usize = 0;
    for (source) |byte| {
        if (byte >= 0x80) return false;
        const char = id_characters[byte];
        target[len] = char;
        len += @intFromBool(char != 0);
    }
    out.len += len;
    return true;
}

/// What each ASCII character becomes in an id. Zero leaves it out.
const id_characters = table: {
    var characters: [0x80]u8 = @splat(0);
    for (&characters, 0..) |*character, byte| {
        if (std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_') character.* = std.ascii.toLower(byte);
    }
    characters[' '] = '-';
    characters['\n'] = '-';
    break :table characters;
};

/// Appends text up to the first byte from `start` that is in `set`, and returns its position.
pub inline fn copyUntil(out: *Output, source: []const u8, start: usize, comptime set: []const u8) usize {
    return out.copyUntilWhere(source, start, set, struct {
        inline fn always(_: []const u8, _: usize) bool {
            return true;
        }
    }.always);
}

/// Like `copyUntil`, but passes over the bytes in `set` for which `stops` is false.
pub inline fn copyUntilWhere(
    out: *Output,
    source: []const u8,
    start: usize,
    comptime set: []const u8,
    comptime stops: fn (source: []const u8, index: usize) callconv(.@"inline") bool,
) usize {
    out.reserve(source.len - start + scan.block_len);
    const target = out.buffer[out.len..];
    var index = start;
    const end = search: while (index < source.len) : (index += scan.block_len) {
        const block = scan.load(source, index);
        target[index - start ..][0..scan.block_len].* = block;
        const hits = scan.hits(block, set);
        if (!@reduce(.Or, hits)) continue;
        var found = @as(scan.Mask, @bitCast(hits)) & scan.within(index, source.len);
        while (found != 0) : (found &= found - 1) {
            const position = index + @ctz(found);
            if (stops(source, position)) break :search position;
        }
    } else source.len;
    out.len += end - start;
    return end;
}

pub inline fn entity(out: *Output, byte: u8) void {
    switch (byte) {
        '&' => out.markup("&amp;"),
        '<' => out.markup("&lt;"),
        '>' => out.markup("&gt;"),
        '"' => out.markup("&quot;"),
        '\'' => out.markup("&#39;"),
        else => unreachable,
    }
}

inline fn reserve(out: *Output, count: usize) void {
    if (out.buffer.len - out.len < count) {
        @branchHint(.unlikely);
        memory.grow(@max(count, out.buffer.len));
        out.buffer = memory.rest();
    }
}
