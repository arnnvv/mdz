//! Markdown reduced to its text: links and images keep only their label.

const std = @import("std");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");

const PlainText = @This();

buffer: []u8,
len: usize = 0,

pub fn of(source: []const u8, buffer: []u8) []const u8 {
    var plain: PlainText = .{ .buffer = buffer };
    var label_end: scan.Memo(scan.finder("]")) = .{};
    var target_end: scan.Memo(scan.finder(")")) = .{};

    var index: usize = 0;
    while (index < source.len) {
        const next = scan.find(source, index, "![");
        plain.append(source[index..next]);
        index = next;
        if (index == source.len) break;

        const label = index + @intFromBool(source[index] == '!') + 1;
        if (label <= source.len and source[label - 1] == '[') {
            const close = label_end.next(source, label);
            if (std.mem.startsWith(u8, source[close..], "](")) {
                const end = target_end.next(source, close + 2);
                if (end < source.len) {
                    plain.append(source[label..close]);
                    index = end + 1;
                    continue;
                }
            }
        }
        plain.append(source[index..][0..1]);
        index += 1;
    }
    return unicode.trim(plain.buffer[0..plain.len]);
}

fn append(plain: *PlainText, source: []const u8) void {
    for (source) |byte| {
        switch (byte) {
            '`', '*', '_', '~' => {},
            else => {
                plain.buffer[plain.len] = byte;
                plain.len += 1;
            },
        }
    }
}
