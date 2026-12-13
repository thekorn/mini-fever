//! A stroke font for signage: capitals, digits, and a little punctuation drawn as thick
//! round-capped strokes with chamfered corners, so text stays crisp at any size.
const std = @import("std");

/// Glyphs are drawn on a grid six units tall, with y pointing down from the cap line.
pub const cap_height = 6.0;

/// Each glyph is strokes separated by `|`; a stroke is x y pairs. A stroke with one point
/// draws a dot.
fn source(ch: u8) []const u8 {
    return switch (ch) {
        'A' => "0 6 0 1 1 0 3 0 4 1 4 6|0 3.5 4 3.5",
        'B' => "0 3 3 3 4 4 4 5 3 6 0 6 0 0 3 0 4 1 4 2 3 3",
        'C' => "4 1 3 0 1 0 0 1 0 5 1 6 3 6 4 5",
        'D' => "0 0 3 0 4 1 4 5 3 6 0 6 0 0",
        'E' => "4 0 0 0 0 6 4 6|0 3 3 3",
        'F' => "4 0 0 0 0 6|0 3 3 3",
        'G' => "4 1 3 0 1 0 0 1 0 5 1 6 3 6 4 5 4 3.5 2.2 3.5",
        'H' => "0 0 0 6|4 0 4 6|0 3 4 3",
        'I' => "0 0 0 6",
        'J' => "4 0 4 5 3 6 1 6 0 5",
        'K' => "0 0 0 6|4 0 0 3.8|1.5 2.6 4 6",
        'L' => "0 0 0 6 4 6",
        'M' => "0 6 0 0 2.5 3 5 0 5 6",
        'N' => "0 6 0 0 4 6 4 0",
        'O', '0' => "1 0 3 0 4 1 4 5 3 6 1 6 0 5 0 1 1 0",
        'P' => "0 6 0 0 3 0 4 1 4 2 3 3 0 3",
        'Q' => "1 0 3 0 4 1 4 5 3 6 1 6 0 5 0 1 1 0|2.6 4.6 4 6",
        'R' => "0 6 0 0 3 0 4 1 4 2 3 3 0 3|2 3 4 6",
        'S' => "4 1 3 0 1 0 0 1 0 2 1 3 3 3 4 4 4 5 3 6 1 6 0 5",
        'T' => "0 0 4 0|2 0 2 6",
        'U' => "0 0 0 5 1 6 3 6 4 5 4 0",
        'V' => "0 0 2 6 4 0",
        'W' => "0 0 1.2 6 2.5 2 3.8 6 5 0",
        'X' => "0 0 4 6|4 0 0 6",
        'Y' => "0 0 2 3 4 0|2 3 2 6",
        'Z' => "0 0 4 0 0 6 4 6",
        '1' => "0 1.4 1.4 0 1.4 6",
        '2' => "0 1 1 0 3 0 4 1 4 2 0 6 4 6",
        '3' => "0 1 1 0 3 0 4 1 4 2 3 3 1.5 3|3 3 4 4 4 5 3 6 1 6 0 5",
        '4' => "3 6 3 0 0 4 4 4",
        '5' => "4 0 0 0 0 3 3 3 4 4 4 5 3 6 1 6 0 5",
        '6' => "4 1 3 0 1 0 0 1 0 5 1 6 3 6 4 5 4 4 3 3 0 3",
        '7' => "0 0 4 0 1.5 6",
        '8' => "1 3 0 2 0 1 1 0 3 0 4 1 4 2 3 3 1 3 0 4 0 5 1 6 3 6 4 5 4 4 3 3",
        '9' => "4 3 1 3 0 2 0 1 1 0 3 0 4 1 4 5 3 6 1 6 0 5",
        '-' => "0 3 2.5 3",
        '+' => "0 3 4 3|2 1 2 5",
        '>' => "0 0 3 3 0 6",
        '/' => "0 6 3 0",
        ':' => "0 1.8|0 4.6",
        '.' => "0 6",
        '*' => "0 3", // a centered dot, used as a separator
        else => "",
    };
}

pub const Point = [2]f32;
pub const max_points = 24;
pub const max_strokes = 4;

pub const Glyph = struct {
    strokes: [max_strokes][max_points]Point = undefined,
    lens: [max_strokes]usize = @splat(0),
    count: usize = 0,
    width: f32 = 0,
};

fn parse(comptime text: []const u8) Glyph {
    var g: Glyph = .{};
    if (text.len == 0) return g;
    var strokes = std.mem.splitScalar(u8, text, '|');
    while (strokes.next()) |stroke| {
        var numbers = std.mem.tokenizeScalar(u8, stroke, ' ');
        while (numbers.next()) |x_text| {
            const x = std.fmt.parseFloat(f32, x_text) catch unreachable;
            const y = std.fmt.parseFloat(f32, numbers.next().?) catch unreachable;
            g.strokes[g.count][g.lens[g.count]] = .{ x, y };
            g.lens[g.count] += 1;
            g.width = @max(g.width, x);
        }
        g.count += 1;
    }
    return g;
}

const glyphs = blk: {
    @setEvalBranchQuota(200_000);
    var table: [128]Glyph = undefined;
    for (&table, 0..) |*g, ch| g.* = parse(source(ch));
    break :blk table;
};

/// The glyph for `ch`, upper-casing letters; unknown characters are blank.
pub fn glyph(ch: u8) *const Glyph {
    return &glyphs[std.ascii.toUpper(ch) & 0x7f];
}

/// Horizontal space a character takes in grid units, before tracking.
pub fn advance(ch: u8) f32 {
    if (ch == ' ') return 2.6;
    return glyph(ch).width + 2.2;
}

/// Width of `text` in grid units with `tracking` extra units between characters.
pub fn measure(text: []const u8, tracking: f32) f32 {
    var w: f32 = 0;
    for (text, 0..) |ch, i| {
        w += advance(ch);
        if (i + 1 < text.len) w += tracking;
    }
    // The last character's trailing gap is not part of the visible width.
    if (text.len > 0) w -= 2.2;
    return @max(w, 0);
}
