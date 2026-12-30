const std = @import("std");
const unicode = @import("unicode.zig");
const Typography = @import("Typography.zig");

const Emphasis = @This();

pub const Tag = enum(u8) {
    none,
    open_em,
    close_em,
    open_strong,
    close_strong,
    open_del,
    close_del,

    pub fn len(tag: Tag) usize {
        return switch (tag) {
            .none, .open_em, .close_em => 1,
            .open_strong, .close_strong, .open_del, .close_del => 2,
        };
    }

    pub fn opens(tag: Tag) bool {
        return switch (tag) {
            .open_em, .open_strong, .open_del => true,
            .none, .close_em, .close_strong, .close_del => false,
        };
    }

    pub fn html(tag: Tag) []const u8 {
        return switch (tag) {
            .none => "",
            .open_em => "<em>",
            .close_em => "</em>",
            .open_strong => "<strong>",
            .close_strong => "</strong>",
            .open_del => "<del>",
            .close_del => "</del>",
        };
    }

    pub fn opening(marker: u8, count: usize) Tag {
        if (marker == '~') return .open_del;
        return if (count == 2) .open_strong else .open_em;
    }

    pub fn closing(marker: u8, count: usize) Tag {
        if (marker == '~') return .close_del;
        return if (count == 2) .close_strong else .close_em;
    }
};

const Opener = struct {
    start: u32,
    run: packed struct(u32) {
        unpaired: u29,
        remainder: u2,
        closes: bool,
    },
};

source: []const u8,
tags: []Tag,
openers: []Opener,
len: usize = 0,
bottoms: [3][2][3]usize = @splat(@splat(@splat(0))),

/// `marks` is free while delimiters are being paired, so the openers borrow its memory.
pub fn init(source: []const u8, tags: []Tag, marks: []Typography.Mark) Emphasis {
    comptime std.debug.assert(@sizeOf(Opener) == @sizeOf(Typography.Mark));
    return .{ .source = source, .tags = tags, .openers = @ptrCast(marks) };
}

pub const Run = struct {
    end: usize,
    opens: bool,
    closes: bool,

    pub fn read(source: []const u8, start: usize, limit: usize) Run {
        const marker = source[start];
        var end = start + 1;
        while (end < limit and source[end] == marker) end += 1;
        if (marker == '~' and end - start != 2) return .{ .end = end, .opens = false, .closes = false };

        const before: Side = if (start == 0) .space else .of(source[start - 1], source[0..start], unicode.last);
        const after: Side = if (end == source.len) .space else .of(source[end], source[end..], unicode.first);
        const left = isFlanking(before, after);
        const right = isFlanking(after, before);
        return .{
            .end = end,
            .opens = left and (marker != '_' or !right or before == .punctuation),
            .closes = right and (marker != '_' or !left or after == .punctuation),
        };
    }
};

pub fn add(emphasis: *Emphasis, start: usize, limit: usize) usize {
    const run: Run = .read(emphasis.source, start, limit);
    const remainder: u2 = @intCast((run.end - start) % 3);
    const index = if (run.closes) emphasis.close(start, run.end, run.opens, remainder) else start;
    if (run.opens and index < run.end) {
        emphasis.openers[emphasis.len] = .{
            .start = @intCast(index),
            .run = .{ .unpaired = @intCast(run.end - index), .remainder = remainder, .closes = run.closes },
        };
        emphasis.len += 1;
    }
    return run.end;
}

fn close(emphasis: *Emphasis, start: usize, end: usize, opens: bool, remainder: u2) usize {
    const marker = emphasis.source[start];
    const kind: usize = switch (marker) {
        '*' => 0,
        '_' => 1,
        else => 2,
    };
    const bottom = &emphasis.bottoms[kind][@intFromBool(opens)][remainder];
    var index = start;
    while (index < end) {
        const position = emphasis.findOpener(marker, opens, remainder, bottom.*) orelse {
            bottom.* = start;
            break;
        };
        const opener = &emphasis.openers[position];
        const count: usize = if (end - index >= 2 and opener.run.unpaired >= 2) 2 else 1;
        opener.run.unpaired -= @intCast(count);
        emphasis.tags[opener.start + opener.run.unpaired] = .opening(marker, count);
        emphasis.tags[index] = .closing(marker, count);
        index += count;
        emphasis.len = if (opener.run.unpaired > 0) position + 1 else position;
    }
    return index;
}

fn findOpener(emphasis: *const Emphasis, marker: u8, opens: bool, remainder: u2, bottom: usize) ?usize {
    var index = emphasis.len;
    while (index > 0) {
        index -= 1;
        const opener = emphasis.openers[index];
        if (opener.start < bottom) return null;
        if (emphasis.source[opener.start] != marker) continue;
        // When either run could both open and close, their lengths must not add up to a multiple of
        // three, unless both are multiples of three. Strikethrough has no such rule.
        const ambiguous = marker != '~' and (opens or opener.run.closes);
        if (!ambiguous or @as(usize, opener.run.remainder) + remainder != 3) return index;
    }
    return null;
}

fn isFlanking(outer: Side, inner: Side) bool {
    return switch (inner) {
        .space => false,
        .punctuation => outer != .word,
        .word => true,
    };
}

const Side = enum {
    space,
    punctuation,
    word,

    inline fn of(byte: u8, text: []const u8, comptime read: anytype) Side {
        return if (byte < 0x80) ascii[byte] else ofChar(read(text).code);
    }

    const ascii = table: {
        var sides: [0x80]Side = undefined;
        for (&sides, 0..) |*side, byte| {
            const is_punctuation = std.ascii.isGraphical(byte) and !std.ascii.isAlphanumeric(byte);
            side.* = if (is_punctuation) .punctuation else if (unicode.isSpace(byte)) .space else .word;
        }
        break :table sides;
    };

    fn ofChar(char: u21) Side {
        if (unicode.isSpace(char)) return .space;
        const is_word = unicode.isLetterOrNumber(char) or unicode.isMark(char) or unicode.isHidden(char);
        return if (is_word) .word else .punctuation;
    }
};
