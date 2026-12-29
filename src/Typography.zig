//! Smart quotes and ellipses within a run of plain text.

const std = @import("std");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");
const Output = @import("Output.zig");

const Typography = @This();

/// Bytes that end a run because they may start an inline construct.
const special = "\\`![*_~\n";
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

/// Writes the run that begins at `start` and returns its end.
pub fn render(out: *Output, buffer: []Mark, source: []const u8, start: usize) usize {
    var index = start;
    while (true) {
        index = out.copyUntil(source, index, special ++ "&<>" ++ candidates);
        if (index == source.len) return index;
        switch (source[index]) {
            '&', '<', '>' => |byte| out.entity(byte),
            '.' => {
                if (std.mem.startsWith(u8, source[index..], "...")) break;
                out.markup(".");
            },
            '\'', '"', candidates[candidates.len - 1] => break,
            else => return index,
        }
        index += 1;
    }

    var typography: Typography = .{ .buffer = buffer };
    const end = typography.collect(source, index);
    const run = source[0..end];
    const marks = typography.buffer[0..typography.len];
    curlApostrophes(marks, run, start);
    curlPairs(marks, .apostrophe, .left_single, .right_single);
    curlPairs(marks, .quote, .left_double, .right_double);
    flipAroundDigit(marks, run, .{ .left_single, .right_single }, "s", .{ .right_single, .right_single });
    flipAroundDigit(marks, run, .{ .right_single, .left_single }, "", .{ .left_single, .right_single });
    flipAroundDigit(marks, run, .{ .right_single, .apostrophe }, "", .{ .left_single, .right_single });

    for (marks) |mark| {
        out.text(run[index..mark.start]);
        switch (mark.kind) {
            inline else => |kind| out.markup(comptime kind.html()),
        }
        index = mark.end();
    }
    out.text(run[index..]);
    return end;
}

/// Records every mark up to the next special byte, and returns that byte's position.
fn collect(typography: *Typography, source: []const u8, start: usize) usize {
    var index = scan.find(source, start, special ++ candidates);
    while (index < source.len) : (index = scan.find(source, index + 1, special ++ candidates)) {
        switch (source[index]) {
            '\'', '"', '.', candidates[candidates.len - 1] => typography.add(source, index),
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
