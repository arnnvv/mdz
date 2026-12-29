//! WebAssembly interface: call `allocate`, write UTF-8 Markdown at the returned
//! address, call `render` with its length, then read that many bytes at `output`.

const std = @import("std");
const memory = @import("memory.zig");
const scan = @import("scan.zig");
const Blocks = @import("Blocks.zig");
const Output = @import("Output.zig");
const Scratch = @import("Scratch.zig");

pub const panic = std.debug.no_panic;

var input: []u8 = &.{};
var html: Output = .{};

export fn allocate(capacity: usize) [*]u8 {
    memory.reset();
    input = memory.alloc(u8, capacity + scan.block_len);
    return input.ptr;
}

export fn render(length: usize) usize {
    const source = normalizeNewlines(input[0..length]);
    var scratch: Scratch = .init(source.len);
    html = .{ .buffer = memory.rest() };
    var blocks: Blocks = .{ .out = &html, .scratch = &scratch };
    blocks.render(source, 0);
    return html.len;
}

export fn output() [*]const u8 {
    return html.buffer.ptr;
}

/// Turns "\r\n" and "\r" into "\n", compacting the text in place.
fn normalizeNewlines(source: []u8) []u8 {
    var index = scan.find(source, 0, "\r");
    var end = index;
    while (index < source.len) {
        const line = index + if (std.mem.startsWith(u8, source[index..], "\r\n")) @as(usize, 2) else 1;
        index = scan.find(source, line, "\r");
        source[end] = '\n';
        end += 1;
        @memmove(source[end..][0 .. index - line], source[line..index]);
        end += index - line;
    }
    return source[0..end];
}
