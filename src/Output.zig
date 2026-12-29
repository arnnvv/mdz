//! The HTML being written. All untrusted text goes through `text` or `attribute`.

const std = @import("std");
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
    out.escape(source, "&<>");
}

/// Appends untrusted text as a double-quoted attribute value.
pub fn attribute(out: *Output, source: []const u8) void {
    out.escape(source, "&<>\"'");
}

pub fn number(out: *Output, value: usize) void {
    if (value >= 10) out.number(value / 10);
    out.markup(&.{'0' + @as(u8, @intCast(value % 10))});
}

fn escape(out: *Output, source: []const u8, comptime set: []const u8) void {
    var index: usize = 0;
    while (index < source.len) {
        index = out.copyUntil(source, index, set);
        if (index == source.len) return;
        out.entity(source[index]);
        index += 1;
    }
}

/// Appends text up to the first byte from `start` that is in `set`, and returns its position.
pub inline fn copyUntil(out: *Output, source: []const u8, start: usize, comptime set: []const u8) usize {
    out.reserve(source.len - start + scan.block_len);
    const target = out.buffer[out.len..];
    var index = start;
    const end = while (index < source.len) : (index += scan.block_len) {
        const block = scan.load(source, index);
        target[index - start ..][0..scan.block_len].* = block;
        const found = scan.matches(block, set) & scan.within(index, source.len);
        if (found != 0) break index + @ctz(found);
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
