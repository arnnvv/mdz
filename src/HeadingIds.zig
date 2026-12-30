//! Unique heading ids, held in a hash trie. The strong hash and the bounded depth
//! keep lookups fast even when the headings are chosen to collide.

const std = @import("std");
const unicode = @import("unicode.zig");
const Output = @import("Output.zig");
const PlainText = @import("PlainText.zig");
const Scratch = @import("Scratch.zig");

const HeadingIds = @This();

const Hash = std.hash.SipHash64(1, 3);

pub const Node = struct {
    /// Where the id was first written in the output.
    start: usize,
    len: usize,
    occurrences: usize,
    children: [4]?*Node,
};

root: ?*Node = null,

/// Writes the id of a heading, numbered if an earlier heading had the same one.
pub fn write(ids: *HeadingIds, out: *Output, scratch: *Scratch, heading: []const u8) void {
    const start = out.len;
    const plain = PlainText.of(heading, scratch.plain);
    if (!out.asciiId(plain)) writeCharacters(out, plain);

    const node = ids.find(out, scratch, start);
    if (node.occurrences > 0) {
        out.markup("-");
        out.number(node.occurrences);
    }
    node.occurrences += 1;
}

fn writeCharacters(out: *Output, plain: []const u8) void {
    var characters: unicode.Lowercase = .{ .source = plain };
    while (characters.next()) |char| {
        switch (char) {
            ' ', '\n' => out.markup("-"),
            '-', '_' => out.markup(&.{@intCast(char)}),
            'İ' => out.markup("i\u{307}"),
            else => if (unicode.isLetterOrNumber(char) or unicode.isMark(char)) {
                var encoded: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(char, &encoded) catch unreachable;
                out.markup(encoded[0..len]);
            },
        }
    }
}

fn find(ids: *HeadingIds, out: *Output, scratch: *Scratch, start: usize) *Node {
    const id = out.buffer[start..out.len];
    var hash = Hash.toInt(id, &@splat(0));
    var link = &ids.root;
    while (link.*) |node| {
        if (std.mem.eql(u8, id, out.buffer[node.start..][0..node.len])) return node;
        link = &node.children[@intCast(hash >> 62)];
        hash <<= 2;
    }
    const node = &scratch.headings[0];
    scratch.headings = scratch.headings[1..];
    node.* = .{ .start = start, .len = id.len, .occurrences = 0, .children = @splat(null) };
    link.* = node;
    return node;
}
