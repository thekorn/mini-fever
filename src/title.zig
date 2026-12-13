//! The title screen: a night bay with a train crossing the viaduct, the Little Local
//! mascot beside the wordmark, and a Start Game button. Drawn on a 960 by 720 design that
//! keeps the artwork centered and extends the landscape to the window's edges.
const std = @import("std");
const assert = std.debug.assert;
const ui = @import("ui.zig");
const scene = @import("scene.zig");
const Vec2 = @import("sim.zig").Vec2;
const Color = scene.Color;
const Scene = scene.Scene;
const rgb = scene.rgb;
const fade = scene.fade;
const splat = @import("sim.zig").splat;
const across = Vec2{ 1, 0 };

fn curve(a: Vec2, b: Vec2, c: Vec2, out: []Vec2) void {
    for (out, 1..) |*point, i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(out.len));
        point.* = a * splat((1 - t) * (1 - t)) + b * splat(2 * t * (1 - t)) + c * splat(t * t);
    }
}

pub const design = Vec2{ 960, 720 };

const ink = rgb(0x091828);
const white = rgb(0xEDF6FF);
const coral = rgb(0xFF7961);
const mint = rgb(0x40DCB1);
const light = rgb(0xFFCF7C);
pub const background = ink;
pub const start_area = ui.Rect{ .min = .{ -124, 316 }, .size = .{ 248, 64 } };

/// Draws one frame and returns whether the player started the game.
pub fn draw(canvas: *Scene, controls: *ui.Ui, size: Vec2, time: f32) bool {
    var p = Poster{ .cv = canvas, .edge = size[0] / 2, .time = time };
    const bottom = (size[1] + design[1]) / 2;
    bay(canvas, p.edge, bottom, time);
    bridge(canvas, p.edge);
    p.railway(bottom);
    p.wordmark();
    return controls.button(canvas, .{
        .label = "Start Game",
        .area = start_area,
        .face = mint,
        .hover = white,
        .ink = ink,
    });
}

const Poster = struct {
    cv: *Scene,
    /// Half the visible width, in design units.
    edge: f32,
    time: f32,

    fn rounded(p: *Poster, x: f32, y: f32, w: f32, h: f32, radius: f32, color: Color) void {
        p.cv.roundRect(.{ x + w / 2, y + h / 2 }, across, w / 2, h / 2, radius, color);
    }

    fn railway(p: *Poster, bottom: f32) void {
        p.train();
        for ([_]f32{ -1, 1 }) |side| {
            const post = side * 375;
            rect(p.cv, post - 3, 455, 6, 86, ink);
            p.rounded(post - 10, 427, 20, 42, 9, ink);
            p.cv.disc(.{ post, 439 }, 6, rgb(0x264055));
            p.cv.disc(.{ post, 457 }, 18, fade(mint, 0.11));
            p.cv.disc(.{ post, 457 }, 6, mint);
            const bank = side * p.edge;
            p.cv.polygon(&.{
                .{ bank, 510 },
                .{ bank - side * 96, 580 },
                .{ bank - side * 290, bottom },
                .{ bank, bottom },
            }, ink);
            pine(p.cv, bank - side * 24, 363 + 20 * side, 214);
            pine(p.cv, bank - side * 72, 468 - 16 * side, 148);
            pine(p.cv, bank - side * 132, 543, 106);
        }
    }

    /// Five carriages behind a cab whose sloped windshield starts where the leading
    /// carriage ends, so the cab never covers passenger windows.
    fn train(p: *Poster) void {
        const cab_width = 46;
        const beam_length = 135;
        const lap = p.edge * 2 + 615 + cab_width + beam_length;
        const nose = @mod(p.time * 72 + p.edge + 162 + beam_length, lap) - p.edge - beam_length;
        const cab = nose - cab_width;
        for (0..5) |i| {
            const x = cab - 115 - @as(f32, @floatFromInt(i)) * 120;
            p.rounded(x, 502, 115, 32, 6, if (i == 0) coral else white);
            if (i == 0) rect(p.cv, cab - 6, 502, 6, 32, coral);
            rect(p.cv, x, 509, 115, 15, ink);
            for (0..8) |j| {
                const window_x = x + 5 + @as(f32, @floatFromInt(j)) * 13.5;
                p.rounded(window_x, 512, 10, 9, 2, light);
            }
            rect(p.cv, x, 527, 115, 5, coral);
            rect(p.cv, x - 5, 533, 120, 4, ink);
            for ([_]f32{ 11, 23, 91, 103 }) |wheel| p.cv.disc(.{ x + wheel, 536 }, 4, ink);
        }
        var body: [2 + 8 + 1 + 8 + 1]Vec2 = undefined;
        body[0] = .{ cab, 502 };
        body[1] = .{ cab + 14, 502 };
        curve(body[1], .{ cab + 24, 502 }, .{ cab + 32, 510 }, body[2..10]);
        body[10] = .{ nose + 2, 526 };
        curve(body[10], .{ nose + 7, 534 }, .{ nose - 2, 534 }, body[11..19]);
        body[19] = .{ cab, 534 };
        p.cv.polygon(&body, coral);
        p.cv.polygon(&.{
            .{ cab, 509 },      .{ cab + 24, 509 },
            .{ cab + 39, 524 }, .{ cab, 524 },
        }, ink);
        p.cv.polygon(&.{
            .{ cab + 6, 512 },  .{ cab + 22, 512 },
            .{ cab + 31, 521 }, .{ cab + 6, 521 },
        }, light);
        rect(p.cv, cab, 524, cab_width, 3, white);
        const beam = fade(rgb(0xFFD17E), 0.43);
        const clear = fade(beam, 0);
        p.cv.gradient(.{ nose, 517 }, .{ beam_length, 22 }, .{ beam, clear, clear, beam });
        p.cv.disc(.{ nose, 526 }, 5, light);
        p.cv.disc(.{ nose, 526 }, 3, white);
    }

    /// The mascot, a friendly little train face; `drop` draws its shadow that far below.
    fn littleLocal(p: *Poster, drop: f32) void {
        const amber = rgb(0xFFC659);
        const navy = rgb(0x112235);
        const ratio = 1.18;
        const shadow = drop != 0;
        const at = struct {
            fn f(x: f32, y: f32, d: f32) Vec2 {
                return .{ -359 + x * ratio, 149 + y * ratio + d };
            }
        }.f;
        p.cv.concave(&.{
            at(24, 74, drop), at(76, 74, drop), at(91, 94, drop), at(77, 94, drop),
            at(73, 88, drop), at(27, 88, drop), at(23, 94, drop), at(9, 94, drop),
        }, if (shadow) ink else white);
        const roof = if (shadow) ink else white;
        const base = if (shadow) ink else coral;
        p.cv.box(at(50, 10, drop), .{ 1, 0 }, 11 * ratio, 7 * ratio, if (shadow) ink else amber);
        p.cv.roundRect(at(50, 33, drop), .{ 1, 0 }, 37 * ratio, 21 * ratio, 21 * ratio, roof);
        p.cv.box(at(50, 43, drop), .{ 1, 0 }, 37 * ratio, 10 * ratio, roof);
        p.cv.roundRect(at(50, 64.5, drop), .{ 1, 0 }, 37 * ratio, 13.5 * ratio, 13.5 * ratio, base);
        p.cv.box(at(50, 58, drop), .{ 1, 0 }, 37 * ratio, 7 * ratio, base);
        if (shadow) return;

        p.cv.roundRect(at(50, 34, 0), .{ 1, 0 }, 28 * ratio, 10 * ratio, 10 * ratio, navy);
        p.cv.box(at(50, 39, 0), .{ 1, 0 }, 28 * ratio, 5 * ratio, navy);
        var arc: [8]Vec2 = undefined;
        for ([_]f32{ -1, 1 }) |side| {
            const x = 50 + side * 14;
            arc[0] = at(x - 4, 38, 0);
            curve(arc[0], at(x, 30, 0), at(x + 4, 38, 0), arc[1..]);
            p.cv.polyline(&arc, 4 * ratio, white);
            p.cv.disc(at(50 + side * 22, 63, 0), 6 * ratio, amber);
        }
        arc[0] = at(43, 62, 0);
        curve(arc[0], at(50, 71, 0), at(57, 62, 0), arc[1..]);
        p.cv.polyline(&arc, 4 * ratio, navy);
    }

    /// Slanted lettering on a ten-unit cap height, with a deep offset shadow.
    fn wordmark(p: *Poster) void {
        const ratio = 0.86;
        for ([_]f32{ 1, 0 }) |shadow| {
            p.littleLocal(shadow * 8 * ratio);
            var x: f32 = -316;
            for ("MINI FEVER") |letter| {
                const color = if (shadow != 0) ink else if (x < -60) white else coral;
                const outlines: []const []const [2]f32 = switch (letter) {
                    'M' => &.{&.{
                        .{ 0, 0 },     .{ 2.7, 0 },   .{ 4.5, 4 },  .{ 6.3, 0 },
                        .{ 9, 0 },     .{ 9, 10 },    .{ 6.4, 10 }, .{ 6.4, 4.7 },
                        .{ 4.5, 8.5 }, .{ 2.6, 4.7 }, .{ 2.6, 10 }, .{ 0, 10 },
                    }},
                    'I' => &.{&.{ .{ 0, 0 }, .{ 2.8, 0 }, .{ 2.8, 10 }, .{ 0, 10 } }},
                    'N' => &.{&.{
                        .{ 0, 0 },  .{ 2.6, 0 },  .{ 5.4, 5 }, .{ 5.4, 0 },  .{ 8, 0 },
                        .{ 8, 10 }, .{ 5.4, 10 }, .{ 2.6, 5 }, .{ 2.6, 10 }, .{ 0, 10 },
                    }},
                    'F' => &.{&.{
                        .{ 0, 0 }, .{ 7, 0 },   .{ 7, 2.3 },   .{ 2.8, 2.3 }, .{ 2.8, 4 },
                        .{ 6, 4 }, .{ 6, 6.3 }, .{ 2.8, 6.3 }, .{ 2.8, 10 },  .{ 0, 10 },
                    }},
                    'E' => &.{&.{
                        .{ 0, 0 },     .{ 7, 0 },     .{ 7, 2.3 },   .{ 2.8, 2.3 },
                        .{ 2.8, 3.9 }, .{ 6.2, 3.9 }, .{ 6.2, 6.1 }, .{ 2.8, 6.1 },
                        .{ 2.8, 7.7 }, .{ 7, 7.7 },   .{ 7, 10 },    .{ 0, 10 },
                    }},
                    'V' => &.{&.{
                        .{ 0, 0 },   .{ 3, 0 },  .{ 4.3, 6.7 }, .{ 5.6, 0 },
                        .{ 8.6, 0 }, .{ 6, 10 }, .{ 2.6, 10 },
                    }},
                    'R' => &.{
                        &.{
                            .{ 0, 0 },     .{ 6.6, 0 },   .{ 8, 1.4 },  .{ 8, 5 },
                            .{ 6.4, 6.4 }, .{ 8.4, 10 },  .{ 5.2, 10 }, .{ 3.5, 6.5 },
                            .{ 2.8, 6.5 }, .{ 2.8, 10 },  .{ 0, 10 },   .{ 0, 4.3 },
                            .{ 5.2, 4.3 }, .{ 5.2, 2.2 }, .{ 0, 2.2 },
                        },
                        &.{ .{ 0, 2 }, .{ 2.8, 2 }, .{ 2.8, 5 }, .{ 0, 5 } },
                    },
                    else => &.{},
                };
                for (outlines) |outline| {
                    var points: [16]Vec2 = undefined;
                    for (outline, points[0..outline.len]) |q, *point| {
                        point.* = .{
                            65 + ratio * (x + q[0] * 9 + (5 - q[1]) * 1.7),
                            208 + ratio * ((q[1] - 5) * 10 + shadow * 8),
                        };
                    }
                    p.cv.concave(points[0..outline.len], color);
                }
                x += switch (letter) {
                    'M' => 90,
                    'I' => 35,
                    'N' => 81,
                    ' ' => 24,
                    'V' => 85,
                    else => 71,
                };
            }
        }
    }
};

fn rect(s: *Scene, x: f32, y: f32, w: f32, h: f32, color: Color) void {
    s.box(.{ x + w / 2, y + h / 2 }, across, w / 2, h / 2, color);
}

fn gradient(s: *Scene, edge: f32, y: f32, bottom: f32, a: Color, b: Color) void {
    s.gradient(.{ -edge, y }, .{ 2 * edge, bottom - y }, .{ a, a, b, b });
}

fn bay(s: *Scene, edge: f32, bottom: f32, time: f32) void {
    const top = design[1] - bottom;
    gradient(s, edge, top, 310, rgb(0x0D2038), rgb(0x285178));
    gradient(s, edge, 310, 485, rgb(0x285178), rgb(0xEF967C));
    var rng = std.Random.DefaultPrng.init(42);
    const random = rng.random();
    for (0..145) |i| {
        const x = (2 * random.float(f32) - 1) * edge;
        const y = top + random.float(f32) * (330 - top);
        if (@abs(x) < 355 and y > 140 and y < 275) continue;
        const star = fade(white, 0.54 + 0.26 * @sin(time + x));
        s.disc(.{ x, y }, 0.6 + random.float(f32) * 0.7, star);
        if (i % 14 == 0) {
            s.polygon(&.{ .{ x - 5, y }, .{ x, y - 1 }, .{ x + 5, y }, .{ x, y + 1 } }, star);
            s.polygon(&.{ .{ x, y - 5 }, .{ x + 1, y }, .{ x, y + 5 }, .{ x - 1, y } }, star);
        }
    }
    const moon = rgb(0xFFEBBC);
    var r: f32 = 132;
    while (r > 33) : (r -= 5) s.disc(.{ 414, 144 }, r, fade(moon, 0.016));
    s.disc(.{ 414, 144 }, 33, moon);

    // The peaks frame a low pass at the last light of sunset.
    ridge(s, edge, rgb(0x405F82), &.{
        .{ -640, 270 }, .{ -510, 354 }, .{ -410, 321 }, .{ -235, 424 }, .{ -178, 409 },
        .{ -15, 465 },  .{ 162, 414 },  .{ 205, 424 },  .{ 384, 316 },  .{ 457, 350 },
        .{ 640, 228 },
    });
    ridge(s, edge, rgb(0x234566), &.{
        .{ -640, 305 }, .{ -470, 362 }, .{ -370, 433 }, .{ -302, 416 }, .{ -101, 492 },
        .{ 125, 492 },  .{ 259, 435 },  .{ 314, 431 },  .{ 478, 352 },  .{ 538, 358 },
        .{ 640, 300 },
    });
    ridge(s, edge, rgb(0x163451), &.{
        .{ -640, 341 }, .{ -423, 458 }, .{ -234, 499 },
        .{ 230, 496 },  .{ 473, 418 },  .{ 640, 358 },
    });
    gradient(s, edge, 500, bottom, rgb(0x326584), ink);
    var x = -edge;
    const spacing = @max(19, edge / 128);
    while (x < edge) : (x += spacing) {
        const h = 8 + random.float(f32) * 48;
        rect(s, x, 500 - h, spacing - 1, h, ink);
        if (h > 46) rect(s, x + 6, 494 - h, 5, 7, ink);
        var row: f32 = 7;
        while (row < h - 2) : (row += 7) {
            for ([_]f32{ 3, 8, 13 }) |dx| {
                if (random.float(f32) < 0.35) {
                    const window_color = if (dx == 8) white else light;
                    rect(s, x + dx, 500 - row, 2.5, 3, window_color);
                }
            }
        }
        for (0..8) |_| {
            const y = 502 + random.float(f32) * (bottom - 502);
            const reflection = fade(rgb(0x9CC4D6), 0.26);
            rect(s, x + 6 * @sin(time + y), y, 4 + random.float(f32) * 18, 1.6, reflection);
        }
    }
}

fn ridge(s: *Scene, edge: f32, color: Color, peaks: []const Vec2) void {
    var a = peaks[0];
    a[0] = -edge;
    for (peaks[1..]) |peak| {
        const b = Vec2{ peak[0] * edge / 640, peak[1] };
        s.polygon(&.{ a, b, .{ b[0], 500 }, .{ a[0], 500 } }, color);
        a = b;
    }
}

fn pine(s: *Scene, x: f32, y: f32, h: f32) void {
    for ([_]f32{ 0, 0.24, 0.51 }, [_]f32{ 0.15, 0.22, 0.29 }) |top, width| {
        const peak = y + h * top;
        const base = y + h * (top + 0.49);
        s.polygon(&.{ .{ x, peak }, .{ x - width * h, base }, .{ x + width * h, base } }, ink);
    }
}

/// Each arch costs about 1,200 vertices. Widen the arches beyond 32 per side so a short,
/// wide window cannot exhaust the shared vertex buffer.
const arch_count_side_max = 32;
const arch_span_min = 176;
const pier_half_width = 14;

fn bridge(s: *Scene, edge: f32) void {
    assert(edge > 0);
    const steel = rgb(0x23435C);
    const arch_count_side = @min(@ceil(edge / arch_span_min), arch_count_side_max);
    const span = @max(arch_span_min, edge / arch_count_side);
    const arch_count: usize = 2 * @as(usize, @intFromFloat(arch_count_side));
    assert(arch_count <= 2 * arch_count_side_max);
    const first = -arch_count_side * span;
    for (0..arch_count + 1) |i| {
        const x = first + @as(f32, @floatFromInt(i)) * span;
        if (x <= edge + span / 2) {
            rect(s, x - pier_half_width, 550, 2 * pier_half_width, 125, ink);
            rect(s, x - 20, 657, 40, 18, ink);
            rect(s, x - 22, 675, 44, 4, steel);
        }
    }
    // Wider arches keep the ordinary arch's height, so they flatten instead of rising past
    // the deck.
    const radius = Vec2{ span / 2 - pier_half_width, arch_span_min / 2 - pier_half_width };
    for (0..arch_count) |arch| {
        const x = first + @as(f32, @floatFromInt(arch)) * span;
        assert(x < edge);
        var a = Vec2{ x + pier_half_width, 644 };
        var trim: [33]Vec2 = undefined;
        for (&trim, 0..) |*p, i| {
            const angle = @as(f32, @floatFromInt(i)) * std.math.pi / 32;
            const dir = Vec2{ -@cos(angle), -@sin(angle) };
            const b = Vec2{ x + span / 2, 644 } + dir * radius;
            p.* = b + dir * splat(6);
            s.polygon(&.{ .{ a[0], 554 }, .{ b[0], 554 }, b, a }, ink);
            a = b;
        }
        s.polyline(&trim, 3, steel);
    }
    rect(s, -edge, 540, edge * 2, 16, ink);
    rect(s, -edge, 540, edge * 2, 3, rgb(0x7CABBE));
    rect(s, -edge, 548, edge * 2, 3, steel);
}
