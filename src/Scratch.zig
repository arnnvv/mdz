const memory = @import("memory.zig");
const scan = @import("scan.zig");
const Emphasis = @import("Emphasis.zig");
const HeadingIds = @import("HeadingIds.zig");
const Inline = @import("Inline.zig");
const References = @import("References.zig");
const Table = @import("Table.zig");
const Typography = @import("Typography.zig");

const Scratch = @This();

cell: []u8,
plain: []u8,
pairs: []u32,
marks: []Typography.Mark,
tags: []Emphasis.Tag,
links: []Inline.Link,
alignments: []Table.Alignment,
headings: []HeadingIds.Node,
references: References = .{},

pub fn init(length: usize, lines: usize, brackets: usize) Scratch {
    // The padding lets `scan` read a whole block at the end of any buffer.
    const padded = length + scan.block_len;
    return .{
        .cell = memory.alloc(u8, padded),
        .plain = memory.alloc(u8, padded),
        .pairs = memory.alloc(u32, padded),
        .marks = memory.alloc(Typography.Mark, padded),
        .tags = memory.alloc(Emphasis.Tag, padded),
        .links = memory.alloc(Inline.Link, brackets),
        .alignments = memory.alloc(Table.Alignment, padded),
        .headings = memory.alloc(HeadingIds.Node, lines),
    };
}
