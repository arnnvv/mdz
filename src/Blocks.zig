//! Splits a document into blocks and renders each one.

const std = @import("std");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");
const HeadingIds = @import("HeadingIds.zig");
const Inline = @import("Inline.zig");
const Output = @import("Output.zig");
const Scratch = @import("Scratch.zig");
const Table = @import("Table.zig");

const Blocks = @This();

const max_depth = Inline.max_depth;

out: *Output,
scratch: *Scratch,

/// A line of `document`. The line after the last one is empty and starts beyond the end.
const Line = struct {
    document: []const u8,
    start: usize,
    end: usize,
    has_pipe: bool,

    fn at(document: []const u8, start: usize) Line {
        const pipe = scan.find(document, start, "\n|");
        const has_pipe = pipe < document.len and document[pipe] == '|';
        return .{
            .document = document,
            .start = start,
            .end = if (has_pipe) scan.find(document, pipe, "\n") else @max(start, pipe),
            .has_pipe = has_pipe,
        };
    }

    fn next(line: Line) Line {
        return .at(line.document, line.end + 1);
    }

    fn exists(line: Line) bool {
        return line.start <= line.document.len;
    }

    fn text(line: Line) []const u8 {
        return if (line.exists()) line.document[line.start..line.end] else "";
    }

    /// The document from this line up to, but not including, the line `end`.
    fn upTo(line: Line, end: Line) []const u8 {
        return if (line.start == end.start) "" else line.document[line.start .. end.start - 1];
    }
};

const Block = union(enum) {
    blank,
    fence: Fence,
    heading: Heading,
    rule,
    quote,
    table,
    item: Item,
    paragraph,
};

const Fence = struct {
    marker: []const u8,
    language: []const u8,

    fn read(line: []const u8, indent: usize) ?Fence {
        if (indent > 3) return null;
        const opening = line[indent..];
        const info = std.mem.trimStart(u8, opening, opening[0..1]);
        const marker = opening[0 .. opening.len - info.len];
        if (marker.len < 3 or (marker[0] == '`' and scan.contains(info, "`"))) return null;
        const language = unicode.trim(info);
        for (language) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') {
                return .{ .marker = marker, .language = "" };
            }
        }
        return .{ .marker = marker, .language = language };
    }

    fn isClosedBy(fence: Fence, line: []const u8) bool {
        return std.mem.startsWith(u8, unicode.trimStart(line), fence.marker);
    }
};

const Heading = struct {
    level: usize,
    content: []const u8,

    fn read(line: []const u8) ?Heading {
        const rest = std.mem.trimStart(u8, line, "#");
        const level = line.len - rest.len;
        if (level > 6) return null;
        const content = contentAfterMarker(unicode.trimEndSeparators(rest)) orelse return null;
        const unclosed = std.mem.trimEnd(u8, unicode.trimEnd(content), "#");
        const len = @max(unicode.trimEnd(unclosed).len, unicode.first(content).len);
        if (unicode.containsSeparator(content[0..len])) return null;
        return .{ .level = level, .content = content[0..len] };
    }
};

const Item = struct {
    indent: usize,
    ordered: bool,
    content: []const u8,

    fn read(line: []const u8) ?Item {
        const marker = std.mem.trimStart(u8, line, " ");
        if (marker.len == 0) return null;
        const after_digits = std.mem.trimStart(u8, marker, "0123456789");
        const ordered = after_digits.len < marker.len;
        const rest = if (ordered)
            std.mem.cutPrefix(u8, after_digits, ".") orelse return null
        else switch (marker[0]) {
            '-', '+', '*' => marker[1..],
            else => return null,
        };
        const content = contentAfterMarker(rest) orelse return null;
        if (unicode.containsSeparator(content)) return null;
        return .{ .indent = line.len - marker.len, .ordered = ordered, .content = content };
    }
};

/// The content that whitespace separates from a marker. When nothing else follows the marker,
/// the last whitespace character is the content and the ones before it are the separation.
fn contentAfterMarker(rest: []const u8) ?[]const u8 {
    const content = unicode.trimStart(rest);
    if (content.len == rest.len) return null;
    if (content.len > 0) return content;
    const len = unicode.last(rest).len;
    return if (len == rest.len) null else rest[rest.len - len ..];
}

fn isRule(line: []const u8, indent: usize) bool {
    if (indent > 3) return false;
    const marker = line[indent];
    var count: usize = 0;
    for (line[indent..]) |byte| {
        if (byte == marker) count += 1 else if (byte != ' ') return false;
    }
    return count >= 3;
}

fn classify(blocks: Blocks, line: Line) Block {
    const text = line.text();
    if (text.len == 0) return .blank;
    if (text[0] == '>') return .quote;
    const indent = text.len - std.mem.trimStart(u8, text, " ").len;
    if (indent < text.len) switch (text[indent]) {
        '`', '~' => if (Fence.read(text, indent)) |fence| return .{ .fence = fence },
        '#' => if (indent == 0) if (Heading.read(text)) |heading| return .{ .heading = heading },
        '-', '*', '_' => if (isRule(text, indent)) return .rule,
        else => {},
    };
    if (line.has_pipe and Table.isDivider(line.next().text(), blocks.scratch.cell)) return .table;
    return if (Item.read(text)) |item| .{ .item = item } else .paragraph;
}

/// Renders `document`, whose quotes are unwrapped in place.
pub fn render(blocks: Blocks, document: []u8, depth: usize) void {
    const out = blocks.out;
    if (depth >= max_depth) {
        out.markup("<p>");
        out.text(document);
        out.markup("</p>");
        return;
    }

    var heading_ids: HeadingIds = .{};
    const start = out.len;
    var line: Line = .at(document, 0);
    while (line.exists()) {
        const block = blocks.classify(line);
        if (block == .blank) {
            line = line.next();
            continue;
        }
        if (out.len > start) out.markup("\n");
        line = switch (block) {
            .blank => unreachable,
            .fence => |fence| blocks.renderFence(line, fence),
            .heading => |heading| next: {
                blocks.renderHeading(heading, &heading_ids);
                break :next line.next();
            },
            .rule => next: {
                out.markup("<hr>");
                break :next line.next();
            },
            .quote => blocks.renderQuote(document, line, depth),
            .table => blocks.renderTable(line),
            .item => |item| blocks.renderList(line, item, depth),
            .paragraph => next: {
                const end = blocks.skipParagraph(line.next());
                Inline.renderParagraph(out, blocks.scratch, line.upTo(end));
                break :next end;
            },
        };
    }
}

fn skipParagraph(blocks: Blocks, start: Line) Line {
    var line = start;
    while (blocks.classify(line) == .paragraph) line = line.next();
    return line;
}

fn renderFence(blocks: Blocks, opening: Line, fence: Fence) Line {
    const code = opening.next();
    var closing = code;
    while (closing.exists() and !fence.isClosedBy(closing.text())) closing = closing.next();

    const out = blocks.out;
    out.markup("<pre><code");
    if (fence.language.len > 0) {
        out.markup(" class=\"language-");
        out.markup(fence.language);
        out.markup("\"");
    }
    out.markup(">");
    out.text(code.upTo(closing));
    out.markup("\n</code></pre>");
    return closing.next();
}

fn renderHeading(blocks: Blocks, heading: Heading, ids: *HeadingIds) void {
    const out = blocks.out;
    out.markup("<h");
    out.number(heading.level);
    out.markup(" id=\"");
    ids.write(out, blocks.scratch, heading.content);
    out.markup("\">");
    Inline.render(out, blocks.scratch, heading.content);
    out.markup("</h");
    out.number(heading.level);
    out.markup(">");
}

/// Unwrapping only ever shortens a line, so the quoted text is compacted over its own source.
fn renderQuote(blocks: Blocks, document: []u8, start: Line, depth: usize) Line {
    var end = start.start;
    var last: []const u8 = "";
    // After a list item, the quote continues without its prefix.
    var prefixed = true;
    var line = start;
    while (true) : (line = line.next()) {
        const text = line.text();
        prefixed = prefixed and std.mem.startsWith(u8, text, ">");
        if (prefixed) {
            last = std.mem.cutPrefix(u8, text[1..], " ") orelse text[1..];
        } else if (text.len > 0 and Item.read(last) != null) {
            last = text;
        } else break;

        if (line.start > start.start) {
            document[end] = '\n';
            end += 1;
        }
        const unwrapped = document[end..][0..last.len];
        @memmove(unwrapped, last);
        last = unwrapped;
        end += last.len;
    }
    blocks.out.markup("<blockquote>");
    blocks.render(document[start.start..end], depth + 1);
    blocks.out.markup("</blockquote>");
    return line;
}

fn renderTable(blocks: Blocks, header: Line) Line {
    const divider = header.next();
    const table: Table = .begin(blocks.out, blocks.scratch, header.text(), divider.text());
    var line = divider.next();
    while (line.has_pipe and table.row(line.text())) line = line.next();
    table.end();
    return line;
}

fn renderList(blocks: Blocks, start: Line, first: Item, depth: usize) Line {
    const out = blocks.out;
    if (depth >= max_depth) {
        out.text(start.text());
        return start.next();
    }

    if (first.ordered) out.markup("<ol>") else out.markup("<ul>");
    var line = start;
    while (Item.read(line.text())) |item| {
        if (item.indent != first.indent or item.ordered != first.ordered) break;
        out.markup("<li>");
        Inline.render(out, blocks.scratch, item.content);
        line = line.next();
        if (Item.read(line.text())) |nested| {
            if (nested.indent > first.indent) line = blocks.renderList(line, nested, depth + 1);
        }
        const end = blocks.skipParagraph(line);
        if (end.start > line.start) {
            out.markup(" ");
            Inline.render(out, blocks.scratch, line.upTo(end));
            line = end;
        }
        out.markup("</li>");
    }
    if (first.ordered) out.markup("</ol>") else out.markup("</ul>");
    return line;
}
