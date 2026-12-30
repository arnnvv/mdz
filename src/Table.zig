//! Pipe tables.

const std = @import("std");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");
const Inline = @import("Inline.zig");
const Output = @import("Output.zig");
const Scratch = @import("Scratch.zig");

const Table = @This();

pub const Alignment = enum(u8) {
    none,
    left,
    center,
    right,

    fn of(divider: []const u8) Alignment {
        const right = std.mem.endsWith(u8, divider, ":");
        if (std.mem.startsWith(u8, divider, ":")) return if (right) .center else .left;
        return if (right) .right else .none;
    }

    fn attribute(alignment: Alignment) []const u8 {
        return switch (alignment) {
            .none => "",
            .left => " class=\"align-left\"",
            .center => " class=\"align-center\"",
            .right => " class=\"align-right\"",
        };
    }
};

out: *Output,
scratch: *Scratch,
columns: usize,
alignments: []const Alignment,

/// Opens the table and writes its header row.
pub fn begin(out: *Output, scratch: *Scratch, header: []const u8, divider: []const u8) Table {
    var count: usize = 0;
    var cells: Cells = .of(divider);
    while (cells.next(scratch.cell)) |cell| : (count += 1) scratch.alignments[count] = .of(cell);

    const table: Table = .{
        .out = out,
        .scratch = scratch,
        .columns = countColumns(header),
        .alignments = scratch.alignments[0..count],
    };
    out.markup("<div class=\"prose-table-wrap\"><table><thead>");
    table.writeRow(header, "th");
    out.markup("</thead><tbody>");
    return table;
}

/// Writes a body row, or returns false if the line has a different number of cells.
pub fn row(table: Table, line: []const u8) bool {
    if (countColumns(line) != table.columns) return false;
    table.writeRow(line, "td");
    return true;
}

pub fn end(table: Table) void {
    table.out.markup("</tbody></table></div>");
}

fn writeRow(table: Table, line: []const u8, comptime tag: []const u8) void {
    const out = table.out;
    out.markup("<tr>");
    var column: usize = 0;
    var cells: Cells = .of(line);
    while (cells.next(table.scratch.cell)) |cell| : (column += 1) {
        out.markup("<" ++ tag);
        if (column < table.alignments.len) switch (table.alignments[column]) {
            inline else => |alignment| out.markup(comptime alignment.attribute()),
        };
        out.markup(">");
        Inline.render(out, table.scratch, cell);
        out.markup("</" ++ tag ++ ">");
    }
    out.markup("</tr>");
}

pub fn countColumns(line: []const u8) usize {
    var cells: Cells = .of(line);
    const pipes, const escapes = scan.count(cells.rest.?, "|\\");
    if (escapes == 0) return pipes + 1;
    var count: usize = 0;
    while (cells.nextRaw() != null) count += 1;
    return count;
}

pub fn isDivider(line: []const u8, buffer: []u8) bool {
    var cells: Cells = .of(line);
    while (cells.next(buffer)) |cell| {
        const dashes = std.mem.cutPrefix(u8, cell, ":") orelse cell;
        const rest = std.mem.trimStart(u8, dashes, "-");
        if (rest.len == dashes.len or !(rest.len == 0 or std.mem.eql(u8, rest, ":"))) return false;
    }
    return true;
}

const Cells = struct {
    /// Null once the last cell has been read.
    rest: ?[]const u8,
    /// Whether the last cell holds a backslash.
    has_escape: bool = false,

    fn of(line: []const u8) Cells {
        const trimmed = unicode.trim(line);
        const opened = std.mem.cutPrefix(u8, trimmed, "|") orelse trimmed;
        return .{ .rest = std.mem.cutSuffix(u8, opened, "|") orelse opened };
    }

    /// The next cell, with its escapes removed. `buffer` must hold the whole line.
    fn next(cells: *Cells, buffer: []u8) ?[]const u8 {
        const raw = cells.nextRaw() orelse return null;
        return unicode.trim(if (cells.has_escape) unescape(raw, buffer) else raw);
    }

    fn nextRaw(cells: *Cells) ?[]const u8 {
        const rest = cells.rest orelse return null;
        cells.has_escape = false;
        var index: usize = 0;
        while (true) {
            index = scan.find(rest, index, "|\\");
            if (index >= rest.len) {
                cells.rest = null;
                return rest;
            }
            if (rest[index] == '|') {
                cells.rest = rest[index + 1 ..];
                return rest[0..index];
            }
            cells.has_escape = true;
            index += 2;
        }
    }
};

fn unescape(raw: []const u8, buffer: []u8) []const u8 {
    var len: usize = 0;
    var escaped = false;
    for (raw) |byte| {
        if (byte == '\\' and !escaped) {
            escaped = true;
            continue;
        }
        buffer[len] = byte;
        len += 1;
        escaped = false;
    }
    return buffer[0..len];
}
