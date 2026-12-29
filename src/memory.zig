//! Bump allocation over linear memory. Every render starts from an empty heap.

const std = @import("std");

extern var __heap_base: u8;

var heap_end: usize = 0;

pub fn reset() void {
    heap_end = @intFromPtr(&__heap_base);
}

pub fn alloc(comptime T: type, count: usize) []T {
    const start = std.mem.alignForward(usize, heap_end, @alignOf(T));
    heap_end = start + count * @sizeOf(T);
    if (heap_end > size()) grow(heap_end - size());
    return @as([*]T, @ptrFromInt(start))[0..count];
}

/// Everything after the last allocation. It is the only region that can be extended.
pub fn rest() []u8 {
    return @as([*]u8, @ptrFromInt(heap_end))[0 .. size() - heap_end];
}

pub fn grow(bytes: usize) void {
    const pages = std.math.divCeil(usize, bytes, std.wasm.page_size) catch unreachable;
    if (@wasmMemoryGrow(0, pages) < 0) @trap();
}

fn size() usize {
    return @wasmMemorySize(0) * std.wasm.page_size;
}
