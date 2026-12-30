//! Smart quotes and ellipses within a run of plain text.

const std = @import("std");
const autolink = @import("autolink.zig");
const entity = @import("entity.zig");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");
const Output = @import("Output.zig");

const Typography = @This();

/// Bytes that end a run because they may start an inline construct.
const special = "\\`![*_~\n";
/// Bytes that may belong to an automatic link, which ends a run too.
const link = "<:";
/// Bytes that may start a mark. The last one leads ‘ and ’ in UTF-8.
const candidates = "'\".\xe2";

const Kind = enum(u8) {
    apostrophe,
    quote,
    ellipsis,
    left_single,
    right_single,
    left_double,
    right_double,

    fn html(kind: Kind) []const u8 {
        return switch (kind) {
            .apostrophe => "'",
            .quote => "\"",
            .ellipsis => "…",
            .left_single => "‘",
            .right_single => "’",
            .left_double => "“",
            .right_double => "”",
        };
    }
};

pub const Mark = struct {
    start: u32,
    len: u8,
    kind: Kind,

    fn end(mark: Mark) usize {
        return mark.start + mark.len;
    }
};

buffer: []Mark,
len: usize = 0,

/// Writes the run that begins at `start` and returns its end. Bytes that turn out to be plain text
/// do not end the run as long as it has no marks to pair, and neither do apostrophes within words.
pub fn render(out: *Output, buffer: []Mark, source: []const u8, start: usize) usize {
    var index = start;
    // Where the character before an apostrophe may start.
    var available = start;
    while (true) {
        index = out.copyUntilWhere(source, index, special ++ "&>" ++ link ++ candidates, isActive);
        if (index == source.len) return index;
        switch (source[index]) {
            '&' => {
                index += out.reference(source[index..]);
                continue;
            },
            '>' => out.entity('>'),
            '<', ':' => |byte| {
                if (autolink.startAround(source, index, start)) |end| {
                    // The scheme of a bare URL has been copied already.
                    out.len -= index - end;
                    return end;
                }
                if (byte == '<') out.entity('<') else out.markup(":");
            },
            '\'' => {
                if (!isWithinWord(source, index, available)) break;
                out.markup("’");
                available = index + 2;
            },
            '"', '.', candidates[candidates.len - 1] => break,
            else => return index,
        }
        index += 1;
    }

    var typography: Typography = .{ .buffer = buffer };
    const end = typography.collect(source, index, start);
    const run = source[0..end];
    const marks = typography.buffer[0..typography.len];
    curlApostrophes(marks, run, available);
    curlPairs(marks, .apostrophe, .left_single, .right_single);
    curlPairs(marks, .quote, .left_double, .right_double);
    flipAroundDigit(marks, run, .{ .left_single, .right_single }, "s", .{ .right_single, .right_single });
    flipAroundDigit(marks, run, .{ .right_single, .left_single }, "", .{ .left_single, .right_single });
    flipAroundDigit(marks, run, .{ .right_single, .apostrophe }, "", .{ .left_single, .right_single });

    for (marks) |mark| {
        out.prose(run[index..mark.start]);
        switch (mark.kind) {
            inline else => |kind| out.markup(comptime kind.html()),
        }
        index = mark.end();
    }
    out.prose(run[index..]);
    return end;
}

/// Whether the byte at `index`, which is one of those that `render` looks for, is not plain text.
inline fn isActive(source: []const u8, index: usize) bool {
    const rest = source[index..];
    return switch (rest[0]) {
        '&' => !entity.isNamed(rest),
        '.' => std.mem.startsWith(u8, rest, "..."),
        ':' => std.mem.startsWith(u8, rest, "://"),
        '!' => std.mem.startsWith(u8, rest, "!["),
        // Two spaces make a hard break.
        '\n' => index > 0 and source[index - 1] == ' ',
        candidates[candidates.len - 1] => std.mem.startsWith(u8, rest, "‘") or std.mem.startsWith(u8, rest, "’"),
        else => true,
    };
}

/// Whether the apostrophe at `index` stands between two ASCII letters. `curlApostrophes` would curl
/// it too, and none of the other rules could change it.
inline fn isWithinWord(source: []const u8, index: usize, available: usize) bool {
    return index > available and index + 1 < source.len and
        std.ascii.isAlphabetic(source[index - 1]) and std.ascii.isAlphabetic(source[index + 1]);
}

/// Records every mark from `start` up to the end of the run, and returns that position.
fn collect(typography: *Typography, source: []const u8, start: usize, run_start: usize) usize {
    const set = special ++ link ++ candidates;
    var index = scan.find(source, start, set);
    while (index < source.len) : (index = scan.find(source, index + 1, set)) {
        switch (source[index]) {
            '\'', '"', '.', candidates[candidates.len - 1] => typography.add(source, index),
            '<', ':' => if (autolink.startAround(source, index, run_start)) |end| return end,
            else => return index,
        }
    }
    return source.len;
}

fn add(typography: *Typography, source: []const u8, start: usize) void {
    if (typography.len > 0 and start < typography.buffer[typography.len - 1].end()) return;
    const rest = source[start..];
    const kind: Kind = switch (rest[0]) {
        '\'' => .apostrophe,
        '"' => .quote,
        '.' => if (std.mem.startsWith(u8, rest, "...")) .ellipsis else return,
        else => if (std.mem.startsWith(u8, rest, "‘"))
            .left_single
        else if (std.mem.startsWith(u8, rest, "’"))
            .right_single
        else
            return,
    };
    const len: u8 = switch (kind) {
        .apostrophe, .quote => 1,
        else => 3,
    };
    typography.buffer[typography.len] = .{ .start = @intCast(start), .len = len, .kind = kind };
    typography.len += 1;
}

/// Curls apostrophes between two letters or numbers. Each character joins one apostrophe at most.
fn curlApostrophes(marks: []Mark, run: []const u8, start: usize) void {
    var available = start;
    for (marks) |*mark| {
        if (mark.kind != .apostrophe or mark.start == available or mark.end() == run.len) continue;
        const before = unicode.last(run[available..mark.start]);
        const after = unicode.first(run[mark.end()..]);
        if (unicode.isLetterOrNumber(before.code) and unicode.isLetterOrNumber(after.code)) {
            mark.kind = .right_single;
            available = mark.end() + after.len;
        }
    }
}

/// Curls straight marks two at a time, skipping pairs with nothing between them.
fn curlPairs(marks: []Mark, straight: Kind, left: Kind, right: Kind) void {
    var pending: ?*Mark = null;
    for (marks) |*mark| {
        if (mark.kind != straight) continue;
        const opening = pending orelse {
            pending = mark;
            continue;
        };
        if (opening.end() == mark.start) {
            pending = mark;
        } else {
            opening.kind = left;
            mark.kind = right;
            pending = null;
        }
    }
}

/// Corrects the direction of two marks that enclose a single digit.
fn flipAroundDigit(marks: []Mark, run: []const u8, from: [2]Kind, suffix: []const u8, to: [2]Kind) void {
    var index: usize = 1;
    while (index < marks.len) : (index += 1) {
        const pair = marks[index - 1 ..][0..2];
        if (pair[0].kind == from[0] and pair[1].kind == from[1] and
            pair[0].end() + 1 == pair[1].start and
            std.ascii.isDigit(run[pair[0].end()]) and
            std.mem.startsWith(u8, run[pair[1].end()..], suffix))
        {
            pair[0].kind = to[0];
            pair[1].kind = to[1];
            index += 1;
        }
    }
}
