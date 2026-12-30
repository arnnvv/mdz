//! Link reference definitions, held in a hash trie like the one for heading ids.

const std = @import("std");
const memory = @import("memory.zig");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");
const url = @import("url.zig");

const References = @This();

const Hash = std.hash.SipHash64(1, 3);

const max_label_len = 999;
/// However short the document, links may expand to this many bytes of targets.
const min_budget = 100_000;

/// Slices of the document, neither decoded nor escaped.
pub const Target = url.Target;

pub const Definition = struct {
    label: []const u8,
    target: Target,

    /// Reads a definition, which takes up a whole line.
    pub fn read(line: []const u8) ?Definition {
        const opening = std.mem.trimStart(u8, line, " ");
        if (line.len - opening.len > 3 or !std.mem.startsWith(u8, opening, "[")) return null;
        const inside = opening[1..];
        const len = labelLen(inside);
        if (!std.mem.startsWith(u8, inside[len..], "]:")) return null;
        const label = unicode.trim(inside[0..len]);
        if (label.len == 0) return null;
        const target = url.readTarget(inside[len + 2 ..]) orelse return null;
        return .{ .label = label, .target = target };
    }
};

const Node = struct {
    hash: u64,
    definition: Definition,
    children: [4]?*Node,
};

root: ?*Node = null,
unused: []Node = &.{},
/// How many more bytes of targets `find` may return. Without a limit, many links to one
/// long target would make the output quadratic.
budget: usize = 0,

/// Makes room for every definition that `document` could hold. Returns false if there are none.
pub fn prepare(references: *References, document: []const u8) bool {
    var count: usize = 0;
    var index = scan.find(document, 0, "]");
    while (index < document.len) : (index = scan.find(document, index + 1, "]")) {
        count += @intFromBool(std.mem.startsWith(u8, document[index + 1 ..], ":"));
    }
    if (count == 0) return false;
    references.* = .{
        .unused = memory.alloc(Node, count),
        .budget = @max(min_budget, document.len),
    };
    return true;
}

/// Records a definition, unless an earlier one has the same label.
pub fn add(references: *References, definition: Definition) void {
    const hash = hashOf(definition.label);
    const link = references.locate(definition.label, hash);
    if (link.* != null) return;
    const node = &references.unused[0];
    references.unused = references.unused[1..];
    node.* = .{ .hash = hash, .definition = definition, .children = @splat(null) };
    link.* = node;
}

/// The target defined for `label`, which excludes its brackets.
pub fn find(references: *References, label: []const u8) ?Target {
    if (references.root == null or labelLen(label) != label.len) return null;
    const trimmed = unicode.trim(label);
    if (trimmed.len == 0) return null;
    const node = references.locate(trimmed, hashOf(trimmed)).* orelse return null;

    const target = node.definition.target;
    const len = target.url.len + if (target.title) |title| title.len else 0;
    if (len > references.budget) return null;
    references.budget -= len;
    return target;
}

/// The link that holds the node for `label`, or that would hold it.
fn locate(references: *References, label: []const u8, hash: u64) *?*Node {
    var path = hash;
    var link = &references.root;
    while (link.*) |node| {
        if (node.hash == hash and isSameLabel(node.definition.label, label)) break;
        link = &node.children[@intCast(path >> 62)];
        path <<= 2;
    }
    return link;
}

/// The length of the label that `source` starts with. It ends before the first bracket that is
/// not escaped, or where it would become too long.
fn labelLen(source: []const u8) usize {
    const end = @min(source.len, max_label_len);
    var index: usize = 0;
    while (true) {
        index = scan.find(source[0..end], index, "\\[]");
        if (index == end or source[index] != '\\') return index;
        // An escaped character outside ASCII continues with bytes that are not special.
        index += 2;
        if (index >= end) return end;
    }
}

fn hashOf(label: []const u8) u64 {
    var hash: Hash = .init(&@splat(0));
    var characters: Folded = .{ .rest = label };
    while (characters.next()) |char| hash.update(std.mem.asBytes(&@as(u32, char)));
    return hash.finalInt();
}

fn isSameLabel(a: []const u8, b: []const u8) bool {
    var left: Folded = .{ .rest = a };
    var right: Folded = .{ .rest = b };
    while (left.next()) |char| {
        if (right.next() != char) return false;
    }
    return right.next() == null;
}

/// The characters of a trimmed label, ignoring case and the amount of whitespace.
const Folded = struct {
    rest: []const u8,

    fn next(folded: *Folded) ?u21 {
        if (folded.rest.len == 0) return null;
        const char = unicode.first(folded.rest);
        if (unicode.isSpace(char.code)) {
            folded.rest = unicode.trimStart(folded.rest);
            return ' ';
        }
        folded.rest = folded.rest[char.len..];
        return unicode.fold(char.code);
    }
};
