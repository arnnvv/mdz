//! Links written as a bare URL, or as a URL or mail address in angle brackets.

const std = @import("std");
const entity = @import("entity.zig");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");

pub const Autolink = struct {
    text: []const u8,
    is_mail: bool = false,
    end: usize,
};

/// The position of the first link that starts at or after `start`, or `source.len`.
pub fn find(source: []const u8, start: usize) usize {
    var index = scan.find(source, start, "<:");
    while (index < source.len) : (index = scan.find(source, index + 1, "<:")) {
        if (startAround(source, index, start)) |link| return link;
    }
    return source.len;
}

/// The start of the link that the "<" or ":" at `index` belongs to, if it is not before `start`.
pub fn startAround(source: []const u8, index: usize, start: usize) ?usize {
    if (source[index] == '<') return if (readBracketed(source, index) != null) index else null;
    const bare = startOfBare(source, index) orelse return null;
    return if (bare >= start) bare else null;
}

/// Reads the link that starts at `index`, if there is one.
pub fn readAt(source: []const u8, index: usize) ?Autolink {
    switch (source[index]) {
        '<' => return readBracketed(source, index),
        'h', 'H' => for ([_]usize{ "http".len, "https".len }) |len| {
            const colon = index + len;
            if (colon >= source.len or source[colon] != ':') continue;
            return if (startOfBare(source, colon) == index) read(source, index) else null;
        },
        else => {},
    }
    return null;
}

/// Reads the link at a position that `find` returned. `source` may end before that link does.
pub fn read(source: []const u8, start: usize) ?Autolink {
    if (source[start] == '<') return readBracketed(source, start);
    const end = endOfBare(source, start);
    return .{ .text = source[start..end], .end = end };
}

pub fn readBracketed(source: []const u8, start: usize) ?Autolink {
    const close = scan.find(source, start + 1, "<> \t\n");
    if (close == source.len or source[close] != '>') return null;
    const text = source[start + 1 .. close];
    const is_mail = isMail(text);
    if (!is_mail and schemeLen(text) == null) return null;
    return .{ .text = text, .is_mail = is_mail, .end = close + 1 };
}

/// The length of the scheme that `text` starts with, if anything follows it.
fn schemeLen(text: []const u8) ?usize {
    for ([_][]const u8{ "https://", "http://" }) |scheme| {
        if (text.len > scheme.len and std.ascii.startsWithIgnoreCase(text, scheme)) return scheme.len;
    }
    return null;
}

/// The start of the bare URL whose scheme ends at `colon`.
fn startOfBare(source: []const u8, colon: usize) ?usize {
    if (!std.mem.startsWith(u8, source[colon..], "://")) return null;
    for ([_]usize{ "https".len, "http".len }) |len| {
        if (colon < len) continue;
        const start = colon - len;
        const host = schemeLen(source[start..]) orelse continue;
        if (host != len + "://".len) continue;
        if (!unicode.isLetterOrNumber(unicode.first(source[start + host ..]).code)) return null;
        return if (start == 0 or mayPrecedeBare(unicode.last(source[0..start]).code)) start else null;
    }
    return null;
}

/// Within a word or after a quote, a URL is more likely part of code or markup than a link.
fn mayPrecedeBare(char: u21) bool {
    return switch (char) {
        '*', '_', '~', '(' => true,
        else => unicode.isSpace(char),
    };
}

/// Leaves out punctuation that more likely belongs to the sentence around the URL.
fn endOfBare(source: []const u8, start: usize) usize {
    var end = start;
    var unclosed: isize = 0;
    while (end < source.len) {
        const char = unicode.first(source[end..]);
        switch (char.code) {
            '(' => unclosed += 1,
            ')' => unclosed -= 1,
            '<', '"', '`' => break,
            else => if (unicode.isSpace(char.code)) break,
        }
        end += char.len;
    }
    // The scheme or the host stops this loop, since neither ends in any of these.
    while (true) {
        switch (source[end - 1]) {
            '?', '!', '.', ',', ':', '*', '_', '~', '\'' => end -= 1,
            ';' => end = start + startOfEntity(source[start..end]),
            ')' => {
                if (unclosed >= 0) return end;
                unclosed += 1;
                end -= 1;
            },
            else => return end,
        }
    }
}

/// Where the reference that ends `text` starts, or else the position of its last character.
fn startOfEntity(text: []const u8) usize {
    const semicolon = text.len - 1;
    var start = semicolon;
    while (start > 0 and (std.ascii.isAlphanumeric(text[start - 1]) or text[start - 1] == '#')) start -= 1;
    if (start == 0 or text[start - 1] != '&') return semicolon;
    return if (entity.read(text[start - 1 ..]) != null) start - 1 else semicolon;
}

fn isMail(text: []const u8) bool {
    const at = scan.find(text, 0, "@");
    if (at == 0 or at == text.len) return false;
    for (text[0..at]) |byte| {
        const valid = switch (byte) {
            '.', '!', '#', '$', '%', '&', '\'', '*', '+', '/', '=', '?', '^', '_', '`', '{', '|', '}', '~', '-' => true,
            else => std.ascii.isAlphanumeric(byte),
        };
        if (!valid) return false;
    }
    // Every label is made of letters, digits, and inner hyphens.
    var before: u8 = '.';
    for (text[at + 1 ..]) |byte| {
        const valid = switch (byte) {
            '.' => before != '.' and before != '-',
            '-' => before != '.',
            else => std.ascii.isAlphanumeric(byte),
        };
        if (!valid) return false;
        before = byte;
    }
    return before != '.' and before != '-';
}
