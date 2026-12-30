//! Working buffers, sized once per render so that no step can outgrow them.

const memory = @import("memory.zig");
const scan = @import("scan.zig");
const Emphasis = @import("Emphasis.zig");
const HeadingIds = @import("HeadingIds.zig");
const Inline = @import("Inline.zig");
const References = @import("References.zig");
const Table = @import("Table.zig");
const Typography = @import("Typography.zig");

const Scratch = @This();

/// The unescaped text of the current table cell.
cell: []u8,
/// Link targets and labels reduced to plain text.
plain: []u8,
/// For every opening bracket or code span, the position that closes it. See `Inline`.
pairs: []u32,
marks: []Typography.Mark,
tags: []Emphasis.Tag,
/// The resolved links of the current inline content.
links: []Inline.Link,
alignments: []Table.Alignment,
headings: []HeadingIds.Node,
references: References = .{},

/// `lines` and `brackets` are how many lines and closing square brackets the document has at most.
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
