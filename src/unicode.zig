//! Character properties with the semantics of JavaScript regular expressions.

const std = @import("std");
const scan = @import("scan.zig");
const tables = @import("tables");

/// A packed entry of `tables.properties`; it applies up to the next entry's `first`.
const Properties = packed struct(u32) {
    category: enum(u3) { visible, letter, mark, number, hidden },
    cased: bool,
    case_ignorable: bool,
    first: u27,

    fn of(char: u21) Properties {
        const entries: []const Properties = @ptrCast(&tables.properties);
        const after = std.sort.upperBound(Properties, entries, char, order);
        return entries[after - 1];
    }

    fn order(char: u21, entry: Properties) std.math.Order {
        return std.math.order(char, entry.first);
    }
};

pub const Char = struct {
    code: u21,
    len: usize,
};

pub inline fn first(source: []const u8) Char {
    if (source[0] < 0x80) return .{ .code = source[0], .len = 1 };
    return decode(source);
}

fn decode(source: []const u8) Char {
    const len = std.unicode.utf8ByteSequenceLength(source[0]) catch unreachable;
    return .{ .code = std.unicode.utf8Decode(source[0..len]) catch unreachable, .len = len };
}

pub fn last(source: []const u8) Char {
    var start = source.len - 1;
    while (source[start] & 0xc0 == 0x80) start -= 1;
    return first(source[start..]);
}

pub fn isLetterOrNumber(char: u21) bool {
    if (char < 0x80) return std.ascii.isAlphanumeric(@intCast(char));
    return switch (Properties.of(char).category) {
        .letter, .number => true,
        else => false,
    };
}

pub fn isMark(char: u21) bool {
    return Properties.of(char).category == .mark;
}

/// Whether the character is a control, separator, or otherwise has no visible form.
pub fn isHidden(char: u21) bool {
    return Properties.of(char).category == .hidden;
}

/// Matches `\s`.
pub fn isSpace(char: u21) bool {
    return switch (char) {
        '\t'...'\r', ' ', 0xa0, 0x1680, 0x2000...0x200a => true,
        0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff => true,
        else => false,
    };
}

/// Matches the line terminators that `.` rejects. Newlines never reach a line's text.
fn isSeparator(char: u21) bool {
    return char == 0x2028 or char == 0x2029;
}

pub fn containsSeparator(source: []const u8) bool {
    const lead = "\xe2";
    var index = scan.find(source, 0, lead);
    while (index < source.len) : (index = scan.find(source, index + 1, lead)) {
        if (isSeparator(first(source[index..]).code)) return true;
    }
    return false;
}

pub inline fn trimStart(source: []const u8) []const u8 {
    // Most text neither starts nor ends with whitespace.
    if (source.len == 0 or std.ascii.isGraphical(source[0])) return source;
    return trimSpaceStart(source);
}

fn trimSpaceStart(source: []const u8) []const u8 {
    var rest = source;
    while (rest.len > 0) {
        const char = first(rest);
        if (!isSpace(char.code)) break;
        rest = rest[char.len..];
    }
    return rest;
}

pub inline fn trimEnd(source: []const u8) []const u8 {
    if (source.len == 0 or std.ascii.isGraphical(source[source.len - 1])) return source;
    return trimEndWhile(source, isSpace);
}

pub inline fn trimEndSeparators(source: []const u8) []const u8 {
    if (source.len == 0 or source[source.len - 1] < 0x80) return source;
    return trimEndWhile(source, isSeparator);
}

pub inline fn trim(source: []const u8) []const u8 {
    return trimEnd(trimStart(source));
}

fn trimEndWhile(source: []const u8, comptime matches: fn (u21) bool) []const u8 {
    var rest = source;
    while (rest.len > 0) {
        const char = last(rest);
        if (!matches(char.code)) break;
        rest.len -= char.len;
    }
    return rest;
}

/// The position of the first whitespace character from `start`, or `source.len`.
pub fn findSpace(source: []const u8, start: usize) usize {
    var index = start;
    while (index < source.len) {
        const char = first(source[index..]);
        if (isSpace(char.code)) break;
        index += char.len;
    }
    return index;
}

pub const Lowercase = struct {
    source: []const u8,
    index: usize = 0,

    /// Every mapping is a single character except İ, whose combining dot is left to the caller.
    pub fn next(iterator: *Lowercase) ?u21 {
        if (iterator.index == iterator.source.len) return null;
        const char = first(iterator.source[iterator.index..]);
        defer iterator.index += char.len;
        if (char.code == 'Σ' and iterator.isFinalSigma(char.len)) return 'ς';
        return lowercase(char.code);
    }

    fn isFinalSigma(iterator: Lowercase, len: usize) bool {
        var before = iterator.source[0..iterator.index];
        while (before.len > 0) {
            const char = last(before);
            const properties: Properties = .of(char.code);
            if (!properties.case_ignorable) {
                if (properties.cased) break;
                return false;
            }
            before.len -= char.len;
        } else return false;

        var after = iterator.source[iterator.index + len ..];
        while (after.len > 0) {
            const char = first(after);
            const properties: Properties = .of(char.code);
            if (!properties.case_ignorable) return !properties.cased;
            after = after[char.len..];
        }
        return true;
    }
};

/// Lowercase, with one form of sigma, so that labels can be compared without regard to case.
pub fn fold(char: u21) u21 {
    return if (char == 'ς') 'σ' else lowercase(char);
}

fn lowercase(char: u21) u21 {
    if (char < 0x80) return std.ascii.toLower(@intCast(char));
    const runs: []const tables.Run = &tables.lowercase;
    const run = runs[std.sort.lowerBound(tables.Run, runs, char, orderRun)..];
    if (run.len == 0 or char < run[0].first or (char - run[0].first) % run[0].step != 0) return char;
    return @intCast(@as(i32, char) + run[0].offset);
}

fn orderRun(char: u21, run: tables.Run) std.math.Order {
    return std.math.order(char, run.last);
}
