//! Working buffers, sized once per render so that no step can outgrow them.

const memory = @import("memory.zig");
const scan = @import("scan.zig");
const HeadingIds = @import("HeadingIds.zig");
const Table = @import("Table.zig");
const Typography = @import("Typography.zig");

const Scratch = @This();

/// The unescaped text of the current table cell.
cell: []u8,
/// Link targets and labels reduced to plain text.
plain: []u8,
/// For every opening bracket, the position of the bracket that closes it.
pairs: []u32,
marks: []Typography.Mark,
alignments: []Table.Alignment,
headings: []HeadingIds.Node,

pub fn init(length: usize) Scratch {
    // The padding lets `scan` read a whole block at the end of any buffer.
    const padded = length + scan.block_len;
    return .{
        .cell = memory.alloc(u8, padded),
        .plain = memory.alloc(u8, padded),
        .pairs = memory.alloc(u32, padded),
        .marks = memory.alloc(Typography.Mark, padded),
        .alignments = memory.alloc(Table.Alignment, padded),
        // The shortest heading, "# a" and its newline, takes four bytes.
        .headings = memory.alloc(HeadingIds.Node, padded / 4),
    };
}
