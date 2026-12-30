//! Splits a document into blocks and renders each one.

const std = @import("std");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");
const HeadingIds = @import("HeadingIds.zig");
const Inline = @import("Inline.zig");
const Output = @import("Output.zig");
const References = @import("References.zig");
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
        if (start < document.len and document[start] == '\n') {
            return .{ .document = document, .start = start, .end = start, .has_pipe = false };
        }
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

    /// Like `next`, but does not look for pipes, which mean nothing in code.
    fn nextOfCode(line: Line) Line {
        const start = line.end + 1;
        const end = @max(start, scan.find(line.document, start, "\n"));
        return .{ .document = line.document, .start = start, .end = end, .has_pipe = false };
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

    /// The line that closes the fence whose code begins at `code`, or the one after the last.
    fn findEnd(fence: Fence, code: Line) Line {
        var line = code;
        while (line.exists() and !fence.isClosedBy(line.text())) line = line.nextOfCode();
        return line;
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
    /// The digits of an ordered item's marker. Empty for a bullet.
    number: []const u8,
    content: []const u8,

    /// More digits than this may overflow the counters of a browser.
    const max_digits = 9;

    fn read(line: []const u8) ?Item {
        const marker = std.mem.trimStart(u8, line, " ");
        if (marker.len == 0) return null;
        const after_digits = std.mem.trimStart(u8, marker, "0123456789");
        const number = marker[0 .. marker.len - after_digits.len];
        if (number.len > max_digits) return null;
        const rest = if (number.len > 0)
            std.mem.cutPrefix(u8, after_digits, ".") orelse return null
        else switch (marker[0]) {
            '-', '+', '*' => marker[1..],
            else => return null,
        };
        const content = contentAfterMarker(rest) orelse return null;
        if (unicode.containsSeparator(content)) return null;
        return .{ .indent = line.len - marker.len, .number = number, .content = content };
    }

    fn isOrdered(item: Item) bool {
        return item.number.len > 0;
    }
};

const Task = struct {
    done: bool,
    content: []const u8,

    fn read(item: []const u8) ?Task {
        if (item.len < 4 or item[0] != '[' or item[2] != ']') return null;
        const done = switch (item[1]) {
            ' ' => false,
            'x', 'X' => true,
            else => return null,
        };
        const content = contentAfterMarker(item[3..]) orelse return null;
        return .{ .done = done, .content = content };
    }
};

/// The lines of a quote, without their prefixes.
const Quote = struct {
    line: Line,
    last: []const u8 = "",
    /// After a list item, the quote continues without its prefix.
    prefixed: bool = true,

    fn next(quote: *Quote) ?[]const u8 {
        const text = quote.line.text();
        quote.prefixed = quote.prefixed and std.mem.startsWith(u8, text, ">");
        if (quote.prefixed) {
            quote.last = std.mem.cutPrefix(u8, text[1..], " ") orelse text[1..];
        } else if (text.len > 0 and Item.read(quote.last) != null) {
            quote.last = text;
        } else return null;
        quote.line = quote.line.next();
        return quote.last;
    }
};

const Paragraph = struct {
    content: []const u8,
    /// The heading level that an underline gives the paragraph.
    level: ?usize,
    next: Line,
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

/// The level of the heading that `line` would make of a paragraph above it.
inline fn underlineLevel(line: []const u8) ?usize {
    if (line.len == 0 or (line[0] != ' ' and line[0] != '=' and line[0] != '-')) return null;
    return readUnderline(line);
}

fn readUnderline(line: []const u8) ?usize {
    const underline = std.mem.trimStart(u8, line, " ");
    if (underline.len == 0 or line.len - underline.len > 3) return null;
    const level: usize = switch (underline[0]) {
        '=' => 1,
        '-' => 2,
        else => return null,
    };
    const after = std.mem.trimStart(u8, underline, underline[0..1]);
    return if (std.mem.trimStart(u8, after, " \t").len == 0) level else null;
}

/// The first bytes of the lines that may be more than a paragraph or the header of a table.
const may_start_block: [256]bool = table: {
    var bytes: [256]bool = @splat(false);
    for (" >`~#-*_+0123456789") |byte| bytes[byte] = true;
    break :table bytes;
};

inline fn classify(blocks: Blocks, line: Line) Block {
    const text = line.text();
    if (text.len == 0) return .blank;
    if (!may_start_block[text[0]] and !line.has_pipe) return .paragraph;
    return blocks.classifyMarked(line, text);
}

fn classifyMarked(blocks: Blocks, line: Line, text: []const u8) Block {
    if (text[0] == '>') return .quote;
    const indent = text.len - std.mem.trimStart(u8, text, " ").len;
    if (indent < text.len) switch (text[indent]) {
        '`', '~' => if (Fence.read(text, indent)) |fence| return .{ .fence = fence },
        '#' => if (indent == 0) if (Heading.read(text)) |heading| return .{ .heading = heading },
        '-', '*', '_' => if (isRule(text, indent)) return .rule,
        else => {},
    };
    if (line.has_pipe and blocks.isTableHeader(line)) return .table;
    return if (Item.read(text)) |item| .{ .item = item } else .paragraph;
}

/// A divider without pipes underlines a heading, unless the table has a single column.
fn isTableHeader(blocks: Blocks, line: Line) bool {
    const divider = line.next();
    return Table.isDivider(divider.text(), blocks.scratch.cell) and
        (divider.has_pipe or Table.countColumns(line.text()) == 1);
}

/// Records the link definitions of `document`, which may come after the links that use them.
/// Those within quotes do not count, because unwrapping a quote moves its text.
pub fn collectDefinitions(blocks: Blocks, document: []const u8) void {
    var line: Line = .at(document, 0);
    while (line.exists()) {
        line = switch (blocks.classify(line)) {
            .blank, .heading, .rule => line.next(),
            .fence => |fence| fence.findEnd(line.next()).next(),
            .quote => next: {
                var quote: Quote = .{ .line = line };
                while (quote.next() != null) {}
                break :next quote.line;
            },
            .table => skipTable(line),
            .item => blocks.skipParagraph(line.next()),
            .paragraph => next: {
                const definition = References.Definition.read(line.text()) orelse
                    break :next blocks.readParagraph(line).next;
                blocks.scratch.references.add(definition);
                break :next line.next();
            },
        };
    }
}

fn skipTable(header: Line) Line {
    const columns = Table.countColumns(header.text());
    var line = header.next().next();
    while (line.has_pipe and Table.countColumns(line.text()) == columns) line = line.next();
    return line;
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
        if (block == .paragraph and depth == 0) {
            const text = line.text();
            if ((text[0] == '[' or text[0] == ' ') and References.Definition.read(text) != null) {
                line = line.next();
                continue;
            }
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
                const paragraph = blocks.readParagraph(line);
                if (paragraph.level) |level| {
                    const content = unicode.trim(paragraph.content);
                    blocks.renderHeading(.{ .level = level, .content = content }, &heading_ids);
                } else Inline.renderParagraph(out, blocks.scratch, paragraph.content);
                break :next paragraph.next;
            },
        };
    }
}

fn readParagraph(blocks: Blocks, start: Line) Paragraph {
    var last = start;
    while (true) {
        const line = last.next();
        if (underlineLevel(line.text())) |level| {
            // Only whitespace above it leaves the underline as a rule.
            if (unicode.trimStart(last.text()).len > 0) {
                return .{ .content = start.upTo(line), .level = level, .next = line.next() };
            }
        }
        if (blocks.classify(line) != .paragraph) {
            return .{ .content = start.upTo(line), .level = null, .next = line };
        }
        last = line;
    }
}

fn skipParagraph(blocks: Blocks, start: Line) Line {
    var line = start;
    while (blocks.classify(line) == .paragraph) line = line.next();
    return line;
}

fn renderFence(blocks: Blocks, opening: Line, fence: Fence) Line {
    const code = opening.next();
    const closing = fence.findEnd(code);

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
    switch (heading.level) {
        inline 1...6 => |level| {
            const tag = comptime std.fmt.comptimePrint("h{d}", .{level});
            out.markup("<" ++ tag ++ " id=\"");
            ids.write(out, blocks.scratch, heading.content);
            out.markup("\">");
            Inline.render(out, blocks.scratch, heading.content);
            out.markup("</" ++ tag ++ ">");
        },
        else => unreachable,
    }
}

/// Unwrapping only ever shortens a line, so the quoted text is compacted over its own source.
fn renderQuote(blocks: Blocks, document: []u8, start: Line, depth: usize) Line {
    var end = start.start;
    var quote: Quote = .{ .line = start };
    while (quote.next()) |line| {
        if (end > start.start) {
            document[end] = '\n';
            end += 1;
        }
        const unwrapped = document[end..][0..line.len];
        @memmove(unwrapped, line);
        quote.last = unwrapped;
        end += line.len;
    }
    blocks.out.markup("<blockquote>");
    blocks.render(document[start.start..end], depth + 1);
    blocks.out.markup("</blockquote>");
    return quote.line;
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

    if (first.isOrdered()) {
        out.markup("<ol");
        const number = std.fmt.parseInt(u32, first.number, 10) catch unreachable;
        if (number != 1) {
            out.markup(" start=\"");
            out.number(number);
            out.markup("\"");
        }
        out.markup(">");
    } else out.markup("<ul>");
    var line = start;
    var next: ?Item = first;
    while (next) |item| {
        if (item.indent != first.indent or item.isOrdered() != first.isOrdered()) break;
        if (Task.read(item.content)) |task| {
            out.markup("<li class=\"task\"><input type=\"checkbox\"");
            if (task.done) out.markup(" checked");
            out.markup(" disabled> ");
            Inline.render(out, blocks.scratch, task.content);
        } else {
            out.markup("<li>");
            Inline.render(out, blocks.scratch, item.content);
        }
        line = line.next();
        var following = Item.read(line.text());
        if (following) |nested| {
            if (nested.indent > first.indent) {
                line = blocks.renderList(line, nested, depth + 1);
                following = Item.read(line.text());
            }
        }
        // A line that reads as an item is never part of a paragraph.
        if (following == null) {
            const end = blocks.skipParagraph(line);
            if (end.start > line.start) {
                out.markup(" ");
                Inline.render(out, blocks.scratch, line.upTo(end));
                line = end;
                following = Item.read(line.text());
            }
        }
        out.markup("</li>");
        next = following;
    }
    if (first.isOrdered()) out.markup("</ol>") else out.markup("</ul>");
    return line;
}
