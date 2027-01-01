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
/// Blocks other than lists that are indented further are plain text.
const max_indent = 3;

out: *Output,
scratch: *Scratch,

/// The rest of a line after its indentation, which ends at `column`.
const Indented = struct {
    column: usize,
    text: []const u8,

    const tab_width = 4;

    inline fn read(source: []const u8, start: usize) Indented {
        if (source.len > 0 and std.ascii.isGraphical(source[0])) return .{ .column = start, .text = source };
        return readUpTo(source, start, std.math.maxInt(usize));
    }

    fn readUpTo(source: []const u8, start: usize, limit: usize) Indented {
        var column = start;
        var index: usize = 0;
        while (index < source.len and column < limit) : (index += 1) switch (source[index]) {
            ' ' => column += 1,
            '\t' => column += tab_width - column % tab_width,
            else => break,
        };
        return .{ .column = column, .text = source[index..] };
    }
};

const Line = struct {
    document: []u8,
    start: usize,
    end: usize,
    has_pipe: bool,
    /// Where `start` is on the line. It is only past zero for what follows a list marker.
    column: usize = 0,

    fn at(document: []u8, start: usize) Line {
        var line: Line = .{ .document = document, .start = undefined, .end = undefined, .has_pipe = undefined };
        line.moveTo(start);
        return line;
    }

    fn moveTo(line: *Line, start: usize) void {
        const document = line.document;
        line.start = start;
        line.column = 0;
        line.has_pipe = false;
        if (start < document.len and document[start] == '\n') {
            line.end = start;
            return;
        }
        const pipe = scan.find(document, start, "\n|");
        line.end = @max(start, pipe);
        if (pipe < document.len and document[pipe] == '|') {
            line.has_pipe = true;
            line.end = scan.find(document, pipe, "\n");
        }
    }

    /// The last `len` bytes of the line, which start at `column`.
    fn last(line: Line, len: usize, column: usize) Line {
        var rest = line;
        rest.start = line.end - len;
        rest.column = column;
        return rest;
    }

    fn next(line: Line) Line {
        return .at(line.document, line.end + 1);
    }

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

    fn indented(line: Line) Indented {
        return .read(line.text(), line.column);
    }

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

/// A line and what it starts, which is remembered so that no level of nesting has to find out again.
const Cursor = struct {
    line: Line,
    block: Block,

    inline fn move(cursor: *Cursor, blocks: Blocks, line: Line, parent: Item) void {
        cursor.line = line;
        cursor.block = blocks.classify(line, parent);
    }

    inline fn advance(cursor: *Cursor, blocks: Blocks, parent: Item) void {
        cursor.line.moveTo(cursor.line.end + 1);
        cursor.block = blocks.classify(cursor.line, parent);
    }

    /// Steps from the marker of an item to its content.
    inline fn enter(cursor: *Cursor, blocks: Blocks, item: Item) void {
        cursor.line.start = cursor.line.end - item.content_len;
        cursor.line.column = item.margin;
        cursor.block = blocks.classify(cursor.line, item);
    }

    /// An item stays one in whatever is around it, but other blocks may be indented too far there.
    inline fn leave(cursor: *Cursor, blocks: Blocks, parent: Item) void {
        if (cursor.block != .item) cursor.block = blocks.classify(cursor.line, parent);
    }
};

const Fence = struct {
    marker: u8,
    len: usize,
    column: usize,
    language: []const u8,

    fn read(line: Indented) ?Fence {
        const opening = line.text;
        const info = std.mem.trimStart(u8, opening, opening[0..1]);
        const len = opening.len - info.len;
        if (len < 3 or (opening[0] == '`' and scan.contains(info, "`"))) return null;
        const words = unicode.trim(info);
        return .{
            .marker = opening[0],
            .len = len,
            .column = line.column,
            .language = words[0..unicode.findSpace(words, 0)],
        };
    }

    fn isClosedBy(fence: Fence, line: []const u8) bool {
        if (line.len < fence.len or line[0] != fence.marker) return false;
        const rest = std.mem.trimStart(u8, line, line[0..1]);
        return line.len - rest.len >= fence.len and unicode.trimStart(rest).len == 0;
    }

    /// The line that closes the fence, or the one that ends the item around it.
    fn findEnd(fence: Fence, code: Line, item: Item) Line {
        var line = code;
        while (line.exists()) : (line = line.nextOfCode()) {
            const text = line.indented();
            if (text.column <= item.margin + max_indent and fence.isClosedBy(text.text)) break;
            if (text.column < item.margin and text.text.len > 0) break;
        }
        return line;
    }

    fn skipEnd(fence: Fence, end: Line) Line {
        return if (fence.isClosedBy(end.indented().text)) end.next() else .at(end.document, end.start);
    }
};

const Heading = struct {
    level: usize,
    content: []const u8,

    fn read(line: []const u8) ?Heading {
        const rest = std.mem.trimStart(u8, line, "#");
        const level = line.len - rest.len;
        if (level > 6) return null;
        const content = contentAfterMarker(rest) orelse return null;
        const closed = unicode.trimEnd(content);
        const unclosed = std.mem.trimEnd(u8, closed, "#");
        const text = unicode.trimEnd(unclosed);
        // The closing marker must stand apart, as in "# C #" but not in "# C#".
        const heading = if (text.len < unclosed.len or text.len == 0) text else closed;
        return .{ .level = level, .content = heading };
    }
};

/// A list item, which holds the lines that are indented up to its margin.
const Item = struct {
    indent: usize,
    margin: usize,
    number: u32,
    content_len: usize,
    delimiter: u8,

    const max_digits = 9;
    const max_padding = 4;

    /// Stands for the lack of an item, and so holds every line.
    const none: Item = .{ .indent = 0, .margin = 0, .number = 0, .content_len = 0, .delimiter = 0 };

    fn read(line: Indented) ?Item {
        var number: u32 = 0;
        var digits: usize = 0;
        while (digits < line.text.len and std.ascii.isDigit(line.text[digits])) : (digits += 1) {
            if (digits == max_digits) return null;
            number = number * 10 + (line.text[digits] - '0');
        }
        const marker = line.text[digits..];
        if (marker.len == 0) return null;
        switch (marker[0]) {
            '.', ')' => if (digits == 0) return null,
            '-', '+', '*' => if (digits > 0) return null,
            else => return null,
        }
        const rest = marker[1..];
        const end = line.column + digits + 1;
        var item: Item = .{
            .indent = line.column,
            .margin = end + 1,
            .number = number,
            .content_len = rest.len -| 1,
            .delimiter = marker[0],
        };
        if (rest.len > 1 and rest[0] == ' ' and std.ascii.isGraphical(rest[1])) return item;

        const content = unicode.trimStart(rest);
        if (content.len == rest.len and rest.len > 0) return null;
        const padding = Indented.read(rest, end).column - end;
        if (content.len > 0 and padding > 0 and padding <= max_padding) item.margin = end + padding;
        item.content_len = content.len;
        return item;
    }

    fn isOrdered(item: Item) bool {
        return item.delimiter == '.' or item.delimiter == ')';
    }

    fn mayInterruptParagraph(item: Item) bool {
        return item.content_len > 0 and (!item.isOrdered() or item.number == 1);
    }

    /// Two columns are enough to nest a list, even below a wider marker such as "1.".
    inline fn holds(item: Item, line: Line, block: Block) bool {
        if (item.margin == 0) return true;
        return switch (block) {
            .item => |nested| nested.indent >= @min(item.margin, item.indent + 2),
            else => line.indented().column >= item.margin,
        };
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

const Quote = struct {
    blocks: Blocks,
    item: Item,
    line: Line,
    fence: ?Fence = null,
    ends_in_paragraph: bool = false,

    fn next(quote: *Quote) ?[]const u8 {
        const line = quote.line;
        if (line.start >= line.end) return null;
        const content = read(line, quote.item) orelse lazy: {
            if (!quote.ends_in_paragraph or underlineLevel(line, .none) != null) return null;
            if (quote.blocks.classify(line, .none) != .paragraph) return null;
            break :lazy line.text();
        };
        const is_plain = quote.fence == null and content.len > 0 and !may_start_block[content[0]];
        quote.ends_in_paragraph = if (is_plain) content[0] != '|' else quote.endsInParagraph(line.last(content.len, 0));
        quote.line.moveTo(line.end + 1);
        return content;
    }

    inline fn read(line: Line, item: Item) ?[]const u8 {
        const text = line.indented();
        if (text.column < item.margin or text.column > item.margin + max_indent) return null;
        const content = std.mem.cutPrefix(u8, text.text, ">") orelse return null;
        return std.mem.cutPrefix(u8, content, " ") orelse content;
    }

    /// Whether a line without a marker may continue the paragraph that `content` ends in.
    fn endsInParagraph(quote: *Quote, content: Line) bool {
        if (quote.fence) |fence| {
            if (fence.isClosedBy(std.mem.trimStart(u8, content.text(), " \t>"))) quote.fence = null;
            return false;
        }
        var line = content;
        line.has_pipe = false;
        for (0..max_depth) |_| {
            switch (quote.blocks.classify(line, .none)) {
                .quote => line = line.last(read(line, .none).?.len, 0),
                .item => |item| line = line.last(item.content_len, 0),
                .fence => |fence| {
                    quote.fence = fence;
                    return false;
                },
                .paragraph => return line.text()[0] != '|',
                .blank, .heading, .rule, .table => return false,
            }
        }
        return false;
    }
};

const Paragraph = struct {
    content: []const u8,
    level: ?usize,
};

fn contentAfterMarker(rest: []const u8) ?[]const u8 {
    const content = unicode.trimStart(rest);
    if (content.len == rest.len) return null;
    if (content.len > 0) return content;
    const len = unicode.last(rest).len;
    return if (len == rest.len) null else rest[rest.len - len ..];
}

fn isRule(line: []const u8) bool {
    var count: usize = 0;
    for (line) |byte| {
        if (byte == line[0]) count += 1 else if (byte != ' ' and byte != '\t') return false;
    }
    return count >= 3;
}

inline fn underlineLevel(line: Line, item: Item) ?usize {
    const text = line.text();
    if (text.len == 0) return null;
    return switch (text[0]) {
        ' ', '\t', '=', '-' => readUnderline(line.indented(), item),
        else => null,
    };
}

fn readUnderline(line: Indented, item: Item) ?usize {
    const underline = line.text;
    if (underline.len == 0 or line.column < item.margin or line.column > item.margin + max_indent) return null;
    const level: usize = switch (underline[0]) {
        '=' => 1,
        '-' => 2,
        else => return null,
    };
    const after = std.mem.trimStart(u8, underline, underline[0..1]);
    return if (std.mem.trimStart(u8, after, " \t").len == 0) level else null;
}

const may_start_block: [256]bool = table: {
    var bytes: [256]bool = @splat(false);
    for (" \t>`~#-*_+0123456789") |byte| bytes[byte] = true;
    break :table bytes;
};

inline fn classify(blocks: Blocks, line: Line, item: Item) Block {
    const text = line.text();
    if (text.len == 0) return .blank;
    if (!may_start_block[text[0]] and !line.has_pipe) return .paragraph;
    return blocks.classifyMarked(line, item.margin);
}

fn classifyMarked(blocks: Blocks, line: Line, margin: usize) Block {
    const indented = line.indented();
    const text = indented.text;
    if (text.len == 0) return .blank;
    if (indented.column <= margin + max_indent) switch (text[0]) {
        '>' => return .quote,
        '`', '~' => if (Fence.read(indented)) |fence| return .{ .fence = fence },
        '#' => if (Heading.read(text)) |heading| return .{ .heading = heading },
        '-', '*', '_' => if (isRule(text)) return .rule,
        else => {},
    };
    if (Item.read(indented)) |item| return .{ .item = item };
    return if (line.has_pipe and blocks.isTableHeader(line, margin)) .table else .paragraph;
}

fn isTableHeader(blocks: Blocks, line: Line, margin: usize) bool {
    const divider = line.next();
    return Table.isDivider(divider.text(), blocks.scratch.cell) and
        (divider.has_pipe or Table.countColumns(line.text()) == 1) and
        divider.indented().column >= margin;
}

fn isTableRow(blocks: Blocks, line: Line, item: Item) bool {
    if (!line.has_pipe) return false;
    if (line.text()[0] == '|') return item.margin == 0;
    return switch (blocks.classify(line, item)) {
        .paragraph, .table => item.holds(line, .paragraph),
        else => false,
    };
}

/// Records the link definitions of `document`, which may come after the links that use them.
/// Those within quotes and lists do not count, because unwrapping a quote moves its text.
pub fn collectDefinitions(blocks: Blocks, document: []u8) void {
    var cursor = blocks.cursorAt(document);
    blocks.collect(&cursor, .none, 0);
}

/// Steps over the same lines as `renderBlocks`, so that no definition is in text that moves.
fn collect(blocks: Blocks, cursor: *Cursor, parent: Item, depth: usize) void {
    while (cursor.line.exists()) {
        const line = cursor.line;
        if (cursor.block != .blank and !parent.holds(line, cursor.block)) return;
        const next = switch (cursor.block) {
            .blank, .heading, .rule => line.next(),
            .fence => |fence| fence.skipEnd(fence.findEnd(line.nextOfCode(), parent)),
            .quote => next: {
                var quote: Quote = .{ .blocks = blocks, .item = parent, .line = line };
                while (quote.next() != null) {}
                break :next quote.line;
            },
            .table => next: {
                var row = line.next().next();
                while (blocks.isTableRow(row, parent)) row = row.next();
                break :next row;
            },
            .item => |item| next: {
                if (depth >= max_depth) break :next line.next();
                cursor.enter(blocks, item);
                blocks.collect(cursor, item, depth + 1);
                cursor.leave(blocks, parent);
                continue;
            },
            .paragraph => next: {
                if (depth == 0) if (References.Definition.read(line.text())) |definition| {
                    blocks.scratch.references.add(definition);
                    break :next line.next();
                };
                _ = blocks.readParagraph(cursor, parent);
                continue;
            },
        };
        cursor.move(blocks, next, parent);
    }
}

fn cursorAt(blocks: Blocks, document: []u8) Cursor {
    const line: Line = .at(document, 0);
    return .{ .line = line, .block = blocks.classify(line, .none) };
}

pub fn render(blocks: Blocks, document: []u8, depth: usize) void {
    if (depth >= max_depth) {
        blocks.out.markup("<p>");
        blocks.out.text(document);
        blocks.out.markup("</p>");
        return;
    }
    var heading_ids: HeadingIds = .{};
    var cursor = blocks.cursorAt(document);
    blocks.renderBlocks(&cursor, .none, &heading_ids, depth);
}

/// Renders the blocks that `parent` holds, and leaves the cursor after them.
fn renderBlocks(blocks: Blocks, cursor: *Cursor, parent: Item, heading_ids: *HeadingIds, depth: usize) void {
    const out = blocks.out;
    const start = out.len;
    while (cursor.line.exists()) {
        const line = cursor.line;
        if (cursor.block == .blank) {
            cursor.advance(blocks, parent);
            continue;
        }
        if (!parent.holds(line, cursor.block)) return;
        if (cursor.block == .paragraph and depth == 0) {
            const text = line.text();
            if ((text[0] == '[' or text[0] == ' ') and References.Definition.read(text) != null) {
                cursor.advance(blocks, parent);
                continue;
            }
        }
        if (out.len > start) out.markup("\n");
        const next = switch (cursor.block) {
            .blank => unreachable,
            .fence => |fence| blocks.renderFence(line, fence, parent),
            .heading => |heading| next: {
                blocks.renderHeading(heading, heading_ids);
                break :next line.next();
            },
            .rule => next: {
                out.markup("<hr>");
                break :next line.next();
            },
            .quote => blocks.renderQuote(line, parent, depth),
            .table => blocks.renderTable(line, parent),
            .item => {
                blocks.renderList(cursor, parent, heading_ids, depth);
                continue;
            },
            .paragraph => {
                const paragraph = blocks.readParagraph(cursor, parent);
                if (paragraph.level) |level| {
                    const content = unicode.trim(paragraph.content);
                    blocks.renderHeading(.{ .level = level, .content = content }, heading_ids);
                } else Inline.renderParagraph(out, blocks.scratch, paragraph.content);
                continue;
            },
        };
        cursor.move(blocks, next, parent);
    }
}

/// Lines that are indented less than `parent` asks for still continue its paragraph.
fn readParagraph(blocks: Blocks, cursor: *Cursor, parent: Item) Paragraph {
    const start = cursor.line;
    while (true) {
        cursor.advance(blocks, parent);
        const interrupts = switch (cursor.block) {
            .paragraph => false,
            .item => |item| item.mayInterruptParagraph() or item.indent < parent.margin,
            else => true,
        };
        if (!interrupts or cursor.block == .rule) if (underlineLevel(cursor.line, parent)) |level| {
            const content = textBetween(start, cursor.line);
            cursor.advance(blocks, parent);
            return .{ .content = content, .level = level };
        };
        if (interrupts) return .{ .content = textBetween(start, cursor.line), .level = null };
    }
}

fn textBetween(start: Line, end: Line) []const u8 {
    return std.mem.trimStart(u8, start.upTo(end), " \t");
}

fn renderFence(blocks: Blocks, opening: Line, fence: Fence, parent: Item) Line {
    const code = opening.nextOfCode();
    const end = fence.findEnd(code, parent);

    const out = blocks.out;
    out.markup("<pre><code");
    if (fence.language.len > 0) {
        out.markup(" class=\"language-");
        out.attribute(fence.language);
        out.markup("\"");
    }
    out.markup(">");
    if (fence.column == 0) {
        out.text(code.upTo(end));
        out.markup("\n");
    } else {
        var line = code;
        while (line.start < end.start) : (line = line.nextOfCode()) {
            out.text(Indented.readUpTo(line.text(), 0, fence.column).text);
            out.markup("\n");
        }
    }
    out.markup("</code></pre>");
    return fence.skipEnd(end);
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
fn renderQuote(blocks: Blocks, start: Line, parent: Item, depth: usize) Line {
    const document = start.document;
    var end = start.start;
    var quote: Quote = .{ .blocks = blocks, .item = parent, .line = start };
    while (quote.next()) |line| {
        if (end > start.start) {
            document[end] = '\n';
            end += 1;
        }
        @memmove(document[end..][0..line.len], line);
        end += line.len;
    }
    blocks.out.markup("<blockquote>");
    blocks.render(document[start.start..end], depth + 1);
    blocks.out.markup("</blockquote>");
    return quote.line;
}

fn renderTable(blocks: Blocks, header: Line, parent: Item) Line {
    const divider = header.next();
    const table: Table = .begin(blocks.out, blocks.scratch, header.text(), divider.text());
    var line = divider.next();
    while (blocks.isTableRow(line, parent)) : (line = line.next()) table.row(line.text());
    table.end();
    return line;
}

fn renderList(blocks: Blocks, cursor: *Cursor, parent: Item, heading_ids: *HeadingIds, depth: usize) void {
    const out = blocks.out;
    if (depth >= max_depth) {
        out.text(cursor.line.text());
        return cursor.advance(blocks, parent);
    }

    const first = cursor.block.item;
    if (first.isOrdered()) {
        out.markup("<ol");
        if (first.number != 1) {
            out.markup(" start=\"");
            out.number(first.number);
            out.markup("\"");
        }
        out.markup(">");
    } else out.markup("<ul>");
    while (true) {
        blocks.renderItem(cursor, cursor.block.item, heading_ids, depth + 1);
        cursor.leave(blocks, parent);
        if (cursor.block != .item or cursor.block.item.delimiter != first.delimiter) break;
        if (!parent.holds(cursor.line, cursor.block)) break;
    }
    if (first.isOrdered()) out.markup("</ol>") else out.markup("</ul>");
}

/// The text that an item starts with is not wrapped in a paragraph, so it stays next to its marker.
fn renderItem(blocks: Blocks, cursor: *Cursor, item: Item, heading_ids: *HeadingIds, depth: usize) void {
    const out = blocks.out;
    cursor.enter(blocks, item);
    if (cursor.block == .paragraph) {
        const paragraph = blocks.readParagraph(cursor, item);
        if (paragraph.level) |level| {
            out.markup("<li>");
            blocks.renderHeading(.{ .level = level, .content = unicode.trim(paragraph.content) }, heading_ids);
        } else if (Task.read(paragraph.content)) |task| {
            out.markup("<li class=\"task\"><input type=\"checkbox\"");
            if (task.done) out.markup(" checked");
            out.markup(" disabled> ");
            Inline.render(out, blocks.scratch, task.content);
        } else {
            out.markup("<li>");
            Inline.render(out, blocks.scratch, paragraph.content);
        }
    } else out.markup("<li>");
    if (cursor.block != .item or item.holds(cursor.line, cursor.block)) {
        blocks.renderBlocks(cursor, item, heading_ids, depth);
    }
    out.markup("</li>");
}
