//! SIMD byte searches.

const std = @import("std");

pub const block_len = 16;
pub const Block = @Vector(block_len, u8);
pub const Mask = u16;

/// Reads a block at `index`. It may run past the end of `source`, which is always
/// followed by at least `block_len` readable bytes, so callers must apply `within`.
pub inline fn load(source: []const u8, index: usize) Block {
    const block: *align(1) const Block = @ptrCast(source.ptr + index);
    return block.*;
}

/// The lanes of the block at `index` that lie before `end`.
pub inline fn within(index: usize, end: usize) Mask {
    const remaining = end - index;
    return if (remaining >= block_len) std.math.maxInt(Mask) else below(@intCast(remaining));
}

/// The lanes before `lane`.
pub inline fn below(lane: std.math.Log2Int(Mask)) Mask {
    return (@as(Mask, 1) << lane) - 1;
}

/// The lanes that hold one of the bytes in `set`. At most one of them may be outside ASCII, and
/// it must come last.
pub inline fn matches(block: Block, comptime set: []const u8) Mask {
    return @bitCast(hits(block, set));
}

/// Like `matches`, but as a vector, which is cheaper to test as a whole.
pub inline fn hits(block: Block, comptime set: []const u8) @Vector(block_len, bool) {
    const last = set[set.len - 1];
    if (set.len == 1) return block == @as(Block, @splat(last));
    if (last >= 0x80) return hits(block, set[0 .. set.len - 1]) | hits(block, &.{last});

    // Bit h of low[l] is set when the byte 0xhl is in the set.
    const low, const high = comptime tables: {
        var low: [block_len]u8 = @splat(0);
        var high: [block_len]u8 = @splat(0);
        for (0..8) |nibble| high[nibble] = 1 << nibble;
        for (set) |byte| low[byte & 0xf] |= high[byte >> 4];
        break :tables .{ low, high };
    };
    const candidates = swizzle(low, block & @as(Block, @splat(0xf)));
    const selected = swizzle(high, block >> @splat(4));
    return candidates & selected != @as(Block, @splat(0));
}

/// The first position from `start` that holds a byte in `set`, or `source.len`.
pub fn find(source: []const u8, start: usize, comptime set: []const u8) usize {
    var index = start;
    while (index < source.len) : (index += block_len) {
        const found = hits(load(source, index), set);
        // Testing the lanes together is cheaper than extracting a mask, which most blocks do not need.
        if (!@reduce(.Or, found)) continue;
        const inside = @as(Mask, @bitCast(found)) & within(index, source.len);
        if (inside != 0) return index + @ctz(inside);
    }
    return source.len;
}

pub fn contains(source: []const u8, comptime set: []const u8) bool {
    return find(source, 0, set) < source.len;
}

/// How often each byte of `set` occurs in `source`, in a single pass.
pub fn count(source: []const u8, comptime set: []const u8) [set.len]usize {
    var totals: [set.len]usize = @splat(0);
    var index: usize = 0;
    while (source.len - index >= block_len) {
        // Each lane counts its own matches, for as many blocks as fit in a byte.
        const blocks = @min((source.len - index) / block_len, std.math.maxInt(u8));
        var tallies: [set.len]Block = @splat(@splat(0));
        for (0..blocks) |_| {
            const block = load(source, index);
            inline for (set, &tallies) |byte, *tally| tally.* +%= @intFromBool(block == @as(Block, @splat(byte)));
            index += block_len;
        }
        for (tallies, &totals) |tally, *total| total.* += @reduce(.Add, @as(@Vector(block_len, u16), tally));
    }
    if (index < source.len) {
        const block = load(source, index);
        const inside = within(index, source.len);
        inline for (set, &totals) |byte, *total| total.* += @popCount(matches(block, &.{byte}) & inside);
    }
    return totals;
}

/// Remembers the last result of `search`, so that repeated searches which move
/// forward through hostile input stay linear.
pub fn Memo(comptime search: fn (source: []const u8, start: usize) usize) type {
    return struct {
        start: usize = 1,
        found: usize = 0,

        pub inline fn next(memo: *@This(), source: []const u8, start: usize) usize {
            if (start < memo.start or start > memo.found) {
                memo.* = .{ .start = start, .found = search(source, start) };
            }
            return memo.found;
        }
    };
}

pub fn finder(comptime set: []const u8) fn ([]const u8, usize) usize {
    return struct {
        fn search(source: []const u8, start: usize) usize {
            return find(source, start, set);
        }
    }.search;
}

inline fn swizzle(table: Block, indices: Block) Block {
    return asm (
        \\local.get %[table]
        \\local.get %[indices]
        \\i8x16.swizzle
        \\local.set %[result]
        : [result] "=r" (-> Block),
        : [table] "r" (table),
          [indices] "r" (indices),
    );
}
