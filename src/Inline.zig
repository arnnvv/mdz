//! Links, images, code, emphasis, and text within a block.

const std = @import("std");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");
const url = @import("url.zig");
const Output = @import("Output.zig");
const PlainText = @import("PlainText.zig");
const Scratch = @import("Scratch.zig");
const Typography = @import("Typography.zig");

const Inline = @This();

pub const max_depth = 64;

out: *Output,
scratch: *Scratch,
source: []const u8,
colon: scan.Memo(scan.finder(":")) = .{},
space: scan.Memo(unicode.findSpace) = .{},

pub fn render(out: *Output, scratch: *Scratch, source: []const u8) void {
    var content: Inline = .init(out, scratch, source);
    content.renderRange(0, source.len, 0);
}

pub fn renderParagraph(out: *Output, scratch: *Scratch, source: []const u8) void {
    var paragraph: Inline = .init(out, scratch, source);
    if (paragraph.renderFigure()) return;
    out.markup("<p>");
    paragraph.renderRange(0, source.len, 0);
    out.markup("</p>");
}

fn init(out: *Output, scratch: *Scratch, source: []const u8) Inline {
    if (scan.contains(source, "[")) pairBrackets(source, scratch.pairs);
    return .{ .out = out, .scratch = scratch, .source = source };
}

/// Fills `pairs` for every bracket that opens a pair. While a bracket is open, its entry links to
/// the enclosing one, so an unmatched bracket never points past itself.
fn pairBrackets(source: []const u8, pairs: []u32) void {
    // One more than the position of the innermost open bracket, or zero.
    var square: u32 = 0;
    var round: u32 = 0;
    var index = scan.find(source, 0, "\\[]()");
    while (index < source.len) : (index = scan.find(source, index + 1, "\\[]()")) {
        switch (source[index]) {
            '\\' => index += 1,
            '[' => open(pairs, index, &square),
            ']' => close(pairs, index, &square),
            '(' => open(pairs, index, &round),
            ')' => close(pairs, index, &round),
            else => unreachable,
        }
    }
}

fn open(pairs: []u32, index: usize, innermost: *u32) void {
    pairs[index] = innermost.*;
    innermost.* = @intCast(index + 1);
}

fn close(pairs: []u32, index: usize, innermost: *u32) void {
    if (innermost.* == 0) return;
    const opening = innermost.* - 1;
    innermost.* = pairs[opening];
    pairs[opening] = @intCast(index);
}

/// The position that closes `bracket`, if that is what `index` holds and it is matched.
fn pairOf(content: *const Inline, index: usize, bracket: u8) ?usize {
    if (index >= content.source.len or content.source[index] != bracket) return null;
    const closing = content.scratch.pairs[index];
    return if (closing > index) closing else null;
}

fn renderRange(content: *Inline, start: usize, limit: usize, depth: usize) void {
    const source = content.source[0..limit];
    if (depth >= max_depth) return content.out.text(source[start..]);

    var index = start;
    while (index < limit) {
        index = switch (source[index]) {
            '\\' => content.renderEscape(source, index),
            '\n' => content.renderLineEnd(source, start, index),
            '`' => content.renderCode(source, index),
            '!' => content.renderInlineImage(limit, index),
            '[' => content.renderLink(limit, index, depth),
            '*', '_', '~' => content.renderEmphasis(source, index, depth),
            else => Typography.render(content.out, content.scratch.marks, source, index),
        } orelse literal: {
            content.out.text(source[index..][0..1]);
            break :literal index + 1;
        };
    }
}

fn renderEscape(content: *Inline, source: []const u8, index: usize) ?usize {
    if (index + 1 == source.len) return null;
    const end = index + 1 + unicode.first(source[index + 1 ..]).len;
    content.out.text(source[index + 1 .. end]);
    return end;
}

fn renderLineEnd(content: *Inline, source: []const u8, start: usize, index: usize) ?usize {
    if (!std.mem.endsWith(u8, source[start..index], "  ")) return null;
    content.out.len -= 2;
    content.out.markup("<br>");
    return index + 1;
}

fn renderCode(content: *Inline, source: []const u8, index: usize) ?usize {
    const end = scan.find(source, index + 1, "`");
    if (end == source.len) return null;
    content.out.markup("<code>");
    content.out.text(source[index + 1 .. end]);
    content.out.markup("</code>");
    return end + 1;
}

fn renderLink(content: *Inline, limit: usize, index: usize, depth: usize) ?usize {
    const label_end = content.pairOf(index, '[') orelse return null;
    const target_end = content.pairOf(label_end + 1, '(') orelse return null;
    if (target_end >= limit) return null;

    const target = unicode.trim(content.source[label_end + 2 .. target_end]);
    const kind = url.classify(target, content.scratch.plain);
    if (kind != .unsafe) {
        content.out.markup("<a href=\"");
        content.out.attribute(target);
        content.out.markup("\"");
        if (kind == .web) content.out.markup(" target=\"_blank\" rel=\"noopener noreferrer\"");
        content.out.markup(">");
    }
    content.renderRange(index + 1, label_end, depth + 1);
    if (kind != .unsafe) content.out.markup("</a>");
    return target_end + 1;
}

fn renderEmphasis(content: *Inline, source: []const u8, index: usize, depth: usize) ?usize {
    const marker = source[index];
    const doubled = index + 1 < source.len and source[index + 1] == marker;
    if (marker == '~' and !doubled) return null;
    if (marker == '*' and doubled) {
        if (content.renderLegacyEmphasis(source, index, depth)) |end| return end;
    }

    const start = index + 1 + @intFromBool(doubled);
    const end = findDelimiter(source, start, marker, doubled) orelse return null;
    if (end == start) return null;

    const tag: enum { del, strong, em } = if (marker == '~') .del else if (doubled) .strong else .em;
    switch (tag) {
        inline else => |name| {
            content.out.markup("<" ++ @tagName(name) ++ ">");
            content.renderRange(start, end, depth + 1);
            content.out.markup("</" ++ @tagName(name) ++ ">");
        },
    }
    return end + 1 + @intFromBool(doubled);
}

fn findDelimiter(source: []const u8, start: usize, marker: u8, doubled: bool) ?usize {
    var index = start;
    while (true) : (index += 1) {
        index = switch (marker) {
            inline '*', '_', '~' => |byte| scan.find(source, index, &.{byte}),
            else => unreachable,
        };
        if (index + @intFromBool(doubled) >= source.len) return null;
        if (!doubled or source[index + 1] == marker) return index;
    }
}

/// Renders the `**label* rest:**` form found in older posts.
fn renderLegacyEmphasis(content: *Inline, source: []const u8, index: usize, depth: usize) ?usize {
    const label = index + 2;
    const label_end = scan.find(source, label, "*");
    if (label_end == label or !std.mem.startsWith(u8, source[label_end..], "* ")) return null;
    const rest = label_end + 2;
    const rest_end = content.colon.next(content.source, rest);
    if (rest_end == rest or rest_end >= source.len) return null;
    if (!std.mem.startsWith(u8, source[rest_end..], ":**")) return null;

    content.out.markup("<em><em>");
    content.renderRange(label, label_end, depth + 1);
    content.out.markup("</em> ");
    content.renderRange(rest, rest_end, depth + 1);
    content.out.markup(":</em>*");
    return rest_end + 3;
}

const Image = struct {
    alt: []const u8,
    target: []const u8,
    title: ?[]const u8,
    end: usize,
};

fn readImage(content: *Inline, start: usize, limit: usize) ?Image {
    const source = content.source;
    const alt_end = content.pairOf(start + 1, '[') orelse return null;
    const target_end = content.pairOf(alt_end + 1, '(') orelse return null;
    if (target_end >= limit) return null;

    const inside = unicode.trimStart(source[alt_end + 2 .. target_end]);
    if (inside.len == 0) return null;
    const target_start = target_end - inside.len;
    const space = @min(content.space.next(source, target_start), target_end);
    const after = unicode.trim(source[space..target_end]);
    if (after.len > 0 and !isTitle(after)) return null;
    return .{
        .alt = source[start + 2 .. alt_end],
        .target = source[target_start..space],
        .title = if (after.len > 0) after[1 .. after.len - 1] else null,
        .end = target_end + 1,
    };
}

fn isTitle(source: []const u8) bool {
    return (source[0] == '"' or source[0] == '\'') and
        scan.find(source, 1, "\"'") == source.len - 1;
}

fn renderInlineImage(content: *Inline, limit: usize, index: usize) ?usize {
    const image = content.readImage(index, limit) orelse return null;
    content.renderImage(image, .{ "<span class=\"prose-inline-image\">", "</span>" });
    return image.end;
}

fn renderImage(content: *Inline, image: Image, wrapper: [2][]const u8) void {
    const out = content.out;
    switch (url.classify(image.target, content.scratch.plain)) {
        .relative, .web => {},
        .unsafe, .mail => {
            out.markup("![");
            out.text(image.alt);
            out.markup("](");
            out.text(image.target);
            out.markup(")");
            return;
        },
    }
    out.markup(wrapper[0]);
    out.markup("<img src=\"");
    out.attribute(image.target);
    out.markup("\" alt=\"");
    out.attribute(PlainText.of(image.alt, content.scratch.plain));
    out.markup("\" loading=\"lazy\"");
    if (image.title) |title| {
        out.markup(" title=\"");
        out.attribute(title);
        out.markup("\"");
    }
    out.markup(">");
    out.markup(wrapper[1]);
}

/// Renders a paragraph that starts with an image as a figure captioned by the rest of its text.
fn renderFigure(content: *Inline) bool {
    if (content.source[0] != '!') return false;
    const image = content.readImage(0, content.source.len) orelse return false;
    const caption = unicode.trim(content.source[image.end..]);
    if (std.mem.startsWith(u8, caption, "!")) return false;

    content.out.markup("<figure><div>");
    content.renderImage(image, .{ "", "" });
    content.out.markup("</div>");
    if (caption.len > 0) {
        content.out.markup("<figcaption>");
        render(content.out, content.scratch, caption);
        content.out.markup("</figcaption>");
    }
    content.out.markup("</figure>");
    return true;
}
