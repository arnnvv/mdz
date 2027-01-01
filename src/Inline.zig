const std = @import("std");
const autolink = @import("autolink.zig");
const scan = @import("scan.zig");
const unicode = @import("unicode.zig");
const url = @import("url.zig");
const Emphasis = @import("Emphasis.zig");
const Output = @import("Output.zig");
const PlainText = @import("PlainText.zig");
const Scratch = @import("Scratch.zig");
const Typography = @import("Typography.zig");

const Inline = @This();

pub const max_depth = 64;
const max_ticks = 64;

out: *Output,
scratch: *Scratch,
source: []const u8,
autolinks: scan.Memo(autolink.find) = .{},
is_paired: bool = false,
clear_len: usize = 0,
depth: usize = 0,
links: usize = 0,

pub fn render(out: *Output, scratch: *Scratch, source: []const u8) void {
    if (renderPlain(out, source)) return;
    var content: Inline = .init(out, scratch, source);
    content.renderRange(0, source.len, .text);
}

/// Writes `source` if it has nothing to parse, and otherwise leaves the output as it was.
inline fn renderPlain(out: *Output, source: []const u8) bool {
    const end = out.copyUntil(source, 0, not_plain);
    if (end == source.len) return true;
    out.len -= end;
    return false;
}

pub fn renderParagraph(out: *Output, scratch: *Scratch, source: []const u8) void {
    if (source[0] == '!') {
        var paragraph: Inline = .init(out, scratch, source);
        if (paragraph.renderFigure()) return;
    }
    out.markup("<p>");
    render(out, scratch, source);
    out.markup("</p>");
}

fn init(out: *Output, scratch: *Scratch, source: []const u8) Inline {
    return .{ .out = out, .scratch = scratch, .source = source };
}

fn pair(content: *Inline) void {
    if (content.is_paired) return;
    content.is_paired = true;
    const pairs = content.scratch.pairs[0..content.source.len];
    @memset(pairs, 0);
    pairBackticks(content.source, pairs);
    pairBrackets(content.source, pairs);
}

fn pairBackticks(source: []const u8, pairs: []u32) void {
    var waiting: [max_ticks + 1]u32 = @splat(0);
    var longest: usize = 0;
    var index = scan.find(source, 0, "`");
    while (index < source.len) {
        const len = countTicks(source, index);
        longest = @max(longest, @min(len, max_ticks));
        if (len <= max_ticks) {
            settle(pairs, waiting[len], @intCast(index));
            pairs[index] = 0;
            waiting[len] = @intCast(index + 1);
        }
        if (len > 1 and len - 1 <= max_ticks) {
            pairs[index + 1] = waiting[len - 1];
            waiting[len - 1] = @intCast(index + 2);
        }
        index = scan.find(source, index + len, "`");
    }
    for (waiting[0 .. longest + 1]) |last| settle(pairs, last, 0);
}

fn settle(pairs: []u32, last: u32, closing: u32) void {
    var next = last;
    while (next > 0) {
        const entry = &pairs[next - 1];
        next = entry.*;
        entry.* = closing;
    }
}

fn pairBrackets(source: []const u8, pairs: []u32) void {
    const set = "\\`<[]()";
    var square: u32 = 0;
    var round: u32 = 0;
    var index = scan.find(source, 0, set);
    while (index < source.len) : (index = scan.find(source, index, set)) {
        switch (source[index]) {
            '\\' => index += 1,
            '`' => {
                const len = countTicks(source, index);
                index = if (pairs[index] > 0) pairs[index] + len else index + len;
                continue;
            },
            '<' => if (autolink.readBracketed(source, index)) |link| {
                index = link.end;
                continue;
            },
            '[' => open(pairs, index, &square),
            ']' => close(pairs, index, &square),
            '(' => open(pairs, index, &round),
            ')' => close(pairs, index, &round),
            else => unreachable,
        }
        index += 1;
    }
}

fn open(pairs: []u32, index: usize, innermost: *u32) void {
    pairs[index] = innermost.*;
    innermost.* = @intCast(index + 1);
}

fn close(pairs: []u32, index: usize, innermost: *u32) void {
    if (innermost.* == 0) return;
    const opening = innermost.* - 1;
    innermost.* = pairs[opening];
    pairs[opening] = @intCast(index);
}

fn pairOf(content: *Inline, source: []const u8, index: usize, bracket: u8) ?usize {
    if (index >= source.len or source[index] != bracket) return null;
    if (!content.is_paired) {
        if (bracket == '[') if (content.findClosing(index)) |closing| {
            return if (closing < source.len) closing else null;
        };
        content.pair();
    }
    const closing = content.scratch.pairs[index];
    return if (closing > index and closing < source.len) closing else null;
}

fn findClosing(content: *Inline, index: usize) ?usize {
    const source = content.source;
    const closing = scan.find(source, index + 1, "[]");
    if (closing == source.len or source[closing] == '[') return null;
    if (closing > content.clear_len) {
        const first_hiding = scan.find(source[0..closing], content.clear_len, "\\`<");
        content.clear_len = first_hiding;
        if (first_hiding < closing) return null;
    }
    return closing;
}

const Context = enum {
    text,
    label,
};

fn renderRange(content: *Inline, start: usize, limit: usize, context: Context) void {
    const source = content.source[0..limit];
    if (content.depth >= max_depth) return content.out.text(source[start..]);
    var emphasis: Pending = .{};
    if (content.scratch.references.root != null) {
        content.resolve(source, start, context);
        emphasis.is_resolved = true;
    }

    var index = start;
    while (index < limit) {
        index = switch (source[index]) {
            '\\' => content.renderEscape(source, index),
            '\n' => content.renderLineEnd(source, start, index),
            '`' => content.renderCode(source, index),
            '!' => content.renderInlineImage(source, index),
            '[' => content.renderLink(source, index),
            '*', '_', '~' => content.renderEmphasis(source, index, context, &emphasis),
            else => content.renderText(source, index, context),
        } orelse literal: {
            content.out.text(source[index..][0..1]);
            break :literal index + 1;
        };
    }
}

const Pending = struct {
    is_resolved: bool = false,
    closing: usize = std.math.maxInt(usize),
    len: usize = 0,
};

/// Resolves the emphasis and the reference links of a range, except for those inside link labels.
/// It must step over the same constructs as `renderRange`.
fn resolve(content: *Inline, source: []const u8, start: usize, context: Context) void {
    @memset(content.scratch.tags[start..source.len], .none);
    var emphasis: Emphasis = .init(content.source, content.scratch.tags, content.scratch.marks);
    var index = start;
    var special = scan.find(source, start, resolved_set);
    while (true) {
        if (special < index) special = scan.find(source, index, resolved_set);
        if (special == source.len) return;
        const link = content.autolinks.next(content.source, index);
        if (link < special) {
            index = if (autolink.read(source, link)) |found| found.end else link + 1;
            continue;
        }
        index = special;
        index = switch (source[index]) {
            '\\' => @min(index + 2, source.len),
            '`' => if (content.readCode(source, index)) |code| code.end else index + countTicks(source, index),
            '!' => if (content.resolveLink(source, index + 1, true)) |image|
                if (image.is_loose) index + 1 else image.end
            else
                index + 1,
            '[' => if (content.resolveLink(source, index, context == .text)) |found| found.end else index + 1,
            '*', '_', '~' => emphasis.add(index, source.len),
            else => unreachable,
        };
    }
}

const resolved_set = "\\`![*_~";

fn renderEscape(content: *Inline, source: []const u8, index: usize) ?usize {
    if (index + 1 == source.len) return null;
    const escaped = source[index + 1 ..][0..1];
    if (escaped[0] == '\n') {
        content.out.markup("<br>");
    } else if (unicode.isAsciiPunctuation(escaped[0])) {
        content.out.text(escaped);
    } else return null;
    return index + 2;
}

fn renderLineEnd(content: *Inline, source: []const u8, start: usize, index: usize) usize {
    if (std.mem.endsWith(u8, source[start..index], "  ")) {
        content.out.len -= 2;
        content.out.markup("<br>");
    } else content.out.markup("\n");
    return index + 1;
}

fn renderText(content: *Inline, source: []const u8, index: usize, context: Context) usize {
    const link = autolink.readAt(source, index) orelse
        return Typography.render(content.out, content.scratch.marks, source, index);
    const out = content.out;
    if (context == .label) {
        out.text(source[index..link.end]);
    } else if (link.is_mail) {
        out.markup("<a href=\"mailto:");
        out.attribute(link.text);
        out.markup("\">");
        out.text(link.text);
        out.markup("</a>");
    } else {
        const target = url.resolve(link.text, content.scratch.plain);
        const opened = content.openLink(target, null);
        out.text(target.text);
        if (opened) out.markup("</a>");
    }
    return link.end;
}

fn openLink(content: *Inline, target: url.Url, title: ?[]const u8) bool {
    if (target.kind == .unsafe) return false;
    const out = content.out;
    out.markup("<a href=\"");
    out.attribute(target.text);
    out.markup("\"");
    if (target.kind == .web) out.markup(" target=\"_blank\" rel=\"noopener noreferrer\"");
    content.renderTitle(title);
    out.markup(">");
    return true;
}

fn renderTitle(content: *Inline, title: ?[]const u8) void {
    const text = title orelse return;
    content.out.markup(" title=\"");
    content.out.title(text);
    content.out.markup("\"");
}

const Code = struct {
    content: []const u8,
    end: usize,
};

fn countTicks(source: []const u8, start: usize) usize {
    var end = start;
    while (end < source.len and source[end] == '`') end += 1;
    return end - start;
}

fn readCode(content: *Inline, source: []const u8, index: usize) ?Code {
    const len = countTicks(source, index);
    if (len > max_ticks) return null;
    const closing = content.findTicks(index + len, len) orelse closing: {
        content.pair();
        break :closing content.scratch.pairs[index];
    };
    if (closing <= index or closing + len > source.len) return null;
    return .{ .content = source[index + len .. closing], .end = closing + len };
}

fn findTicks(content: *const Inline, start: usize, len: usize) ?usize {
    if (content.is_paired) return null;
    const next = scan.find(content.source, start, "`");
    return if (next < content.source.len and countTicks(content.source, next) == len) next else null;
}

fn renderCode(content: *Inline, source: []const u8, index: usize) ?usize {
    const out = content.out;
    const code = content.readCode(source, index) orelse {
        const end = index + countTicks(source, index);
        out.text(source[index..end]);
        return end;
    };

    var text = code.content;
    if (isCodeSpace(text[0]) and isCodeSpace(text[text.len - 1]) and
        std.mem.trimStart(u8, text, " \n").len > 0) text = text[1 .. text.len - 1];
    out.markup("<code>");
    while (true) {
        const line_end = scan.find(text, 0, "\n");
        out.text(text[0..line_end]);
        if (line_end == text.len) break;
        out.markup(" ");
        text = text[line_end + 1 ..];
    }
    out.markup("</code>");
    return code.end;
}

fn isCodeSpace(byte: u8) bool {
    return byte == ' ' or byte == '\n';
}

fn renderEmphasis(
    content: *Inline,
    source: []const u8,
    index: usize,
    context: Context,
    emphasis: *Pending,
) ?usize {
    if (!emphasis.is_resolved) {
        if (content.renderSimpleEmphasis(source, index, emphasis)) |end| return end;
        content.resolve(source, index, context);
        emphasis.is_resolved = true;
    }
    const tag = content.scratch.tags[index];
    if (tag == .none) return null;
    const end = index + tag.len();
    if (!tag.opens()) content.depth -= 1;
    if (content.depth < max_depth) content.renderTag(tag) else content.out.text(content.source[index..end]);
    if (tag.opens()) content.depth += 1;
    return end;
}

fn renderTag(content: *Inline, tag: Emphasis.Tag) void {
    switch (tag) {
        inline else => |known| content.out.markup(comptime known.html()),
    }
}

/// Renders a run of delimiters that cannot affect others: one that neither opens nor closes, or
/// one of a pair with only text between them, where the first only opens and the second, of the
/// same length, only closes. `resolve` would treat these alike whatever comes before or after, so
/// it can still start at the first run for which this returns null.
fn renderSimpleEmphasis(content: *Inline, source: []const u8, index: usize, emphasis: *Pending) ?usize {
    if (index == emphasis.closing) {
        content.closeRun(source[index], emphasis.len);
        return index + emphasis.len;
    }
    const run: Emphasis.Run = .read(content.source, index, source.len);
    if (!run.opens and !run.closes) {
        content.out.text(source[index..run.end]);
        return run.end;
    }
    const len = run.end - index;
    if (run.closes or len > 3 or (len == 3 and content.depth + 1 >= max_depth)) return null;

    const out_start = content.out.len;
    content.openRun(source[index], len);
    const plain_end = content.out.copyUntil(source, run.end, not_plain);
    if (closesRun(content.source, plain_end, source.len, source[index], len)) {
        content.closeRun(source[index], len);
        return plain_end + len;
    }
    content.out.len = out_start;

    var next = scan.find(source, run.end, resolved_set ++ "<:");
    while (next < source.len and source[next] == ':') {
        if (autolink.startAround(source, next, run.end) != null) return null;
        next = scan.find(source, next + 1, resolved_set ++ "<:");
    }
    if (!closesRun(content.source, next, source.len, source[index], len)) return null;

    content.openRun(source[index], len);
    emphasis.closing = next;
    emphasis.len = len;
    return run.end;
}

fn openRun(content: *Inline, marker: u8, len: usize) void {
    if (len == 3) content.out.markup("<em>");
    content.renderTag(.opening(marker, @min(len, 2)));
}

fn closeRun(content: *Inline, marker: u8, len: usize) void {
    content.renderTag(.closing(marker, @min(len, 2)));
    if (len == 3) content.out.markup("</em>");
}

fn closesRun(source: []const u8, index: usize, limit: usize, marker: u8, len: usize) bool {
    if (index >= limit or source[index] != marker) return false;
    const run: Emphasis.Run = .read(source, index, limit);
    return run.closes and !run.opens and run.end - index == len;
}

const not_plain = "\\`![*_~\n<:&>'\".\xe2";

pub const Link = struct {
    label: []const u8,
    target: url.Target,
    is_loose: bool = false,
    end: usize,
};

fn readLink(content: *Inline, source: []const u8, index: usize) ?Link {
    const label_end = content.pairOf(source, index, '[') orelse return null;
    if (content.is_paired) {
        const resolved = content.scratch.pairs[label_end];
        if (resolved > 0) return content.scratch.links[resolved - 1];
    }

    const label = source[index + 1 .. label_end];
    const after = label_end + 1;
    const inside = if (after < source.len and source[after] == '(') after + 1 else null;

    if (inside) |start| {
        if (url.readTargetPrefix(source[start..])) |prefix| {
            const end = start + prefix.len;
            if (end < source.len and source[end] == ')') {
                return .{ .label = label, .target = prefix.target, .end = end + 1 };
            }
        }
    }
    if (inside) |start| {
        const end = content.pairOf(source, after, '(') orelse return null;
        const target: url.Target = .{ .url = unicode.trim(source[start..end]) };
        return .{ .label = label, .target = target, .is_loose = true, .end = end + 1 };
    }
    return null;
}

fn resolveLink(content: *Inline, source: []const u8, index: usize, by_reference: bool) ?Link {
    content.pair();
    const label_end = content.pairOf(source, index, '[') orelse return null;
    const inlined = content.readLink(source, index);
    if (content.scratch.pairs[label_end] > 0) return inlined;

    const link = if (!by_reference or (inlined != null and !inlined.?.is_loose))
        inlined
    else
        content.lookUp(source, index, label_end) orelse inlined;
    content.scratch.links[content.links] = link orelse return null;
    content.links += 1;
    content.scratch.pairs[label_end] = @intCast(content.links);
    return link;
}

fn lookUp(content: *Inline, source: []const u8, index: usize, label_end: usize) ?Link {
    const reference = content.readReference(source, index, label_end);
    const target = content.scratch.references.find(reference.label) orelse return null;
    return .{ .label = source[index + 1 .. label_end], .target = target, .end = reference.end };
}

const Reference = struct {
    label: []const u8,
    end: usize,
};

fn readReference(content: *Inline, source: []const u8, index: usize, label_end: usize) Reference {
    const own = source[index + 1 .. label_end];
    const start = label_end + 1;
    const end = content.pairOf(source, start, '[') orelse return .{ .label = own, .end = start };
    const explicit = source[start + 1 .. end];
    return .{ .label = if (explicit.len > 0) explicit else own, .end = end + 1 };
}

fn renderLink(content: *Inline, source: []const u8, index: usize) ?usize {
    const link = content.readLink(source, index) orelse return null;
    const target = url.resolve(link.target.url, content.scratch.plain);
    const opened = content.openLink(target, link.target.title);
    if (!renderPlain(content.out, link.label)) {
        content.depth += 1;
        content.renderRange(index + 1, index + 1 + link.label.len, .label);
        content.depth -= 1;
    }
    if (opened) content.out.markup("</a>");
    return link.end;
}

fn readImage(content: *Inline, source: []const u8, index: usize) ?Link {
    const image = content.readLink(source, index + 1) orelse return null;
    return if (image.is_loose) null else image;
}

fn renderInlineImage(content: *Inline, source: []const u8, index: usize) ?usize {
    const image = content.readImage(source, index) orelse return null;
    content.renderImage(image, source[index..image.end], .{ "<span class=\"prose-inline-image\">", "</span>" });
    return image.end;
}

fn renderImage(content: *Inline, image: Link, literal: []const u8, wrapper: [2][]const u8) void {
    const out = content.out;
    const target = url.resolve(image.target.url, content.scratch.plain);
    switch (target.kind) {
        .relative, .web => {},
        .unsafe, .mail => return out.text(literal),
    }
    out.markup(wrapper[0]);
    out.markup("<img src=\"");
    out.attribute(target.text);
    out.markup("\" alt=\"");
    out.proseAttribute(PlainText.of(image.label, content.scratch.plain));
    out.markup("\" loading=\"lazy\"");
    content.renderTitle(image.target.title);
    out.markup(">");
    out.markup(wrapper[1]);
}

fn renderFigure(content: *Inline) bool {
    const source = content.source;
    if (content.scratch.references.root != null) _ = content.resolveLink(source, 1, true);
    const image = content.readImage(source, 0) orelse return false;
    const caption = unicode.trim(source[image.end..]);
    if (std.mem.startsWith(u8, caption, "!")) return false;

    content.out.markup("<figure><div>");
    content.renderImage(image, source[0..image.end], .{ "", "" });
    content.out.markup("</div>");
    if (caption.len > 0) {
        content.out.markup("<figcaption>");
        render(content.out, content.scratch, caption);
        content.out.markup("</figcaption>");
    }
    content.out.markup("</figure>");
    return true;
}
