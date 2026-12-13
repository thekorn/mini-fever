//! Turns the world into flat colored triangles in the schematic style: thick octilinear lines,
//! outlined station shapes, and small passenger shapes.
const std = @import("std");
const sim = @import("sim.zig");
const Vec2 = sim.Vec2;
const splat = sim.splat;

pub const Vertex = extern struct { pos: [2]f32, color: [4]f32 };
pub const Color = [4]f32;

fn rgb(hex: u24) Color {
    return .{
        @as(f32, @floatFromInt(hex >> 16)) / 255,
        @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255,
        @as(f32, @floatFromInt(hex & 0xff)) / 255,
        1,
    };
}

pub const background = rgb(0xF4F1EA);
const ink = rgb(0x2B2B2B);
const paper = rgb(0xFFFFFF);
const line_color = rgb(0xE5483B);
const preview_color = rgb(0xF2A79F);
const crowded_color = Color{ 0.9, 0.28, 0.23, 0.18 };
const faded = rgb(0xA8A196);

const station_size = 22;
const line_width = 10;
pub const pick_radius = 34;

/// What the player is doing with the mouse, for drawing previews and highlights.
pub const Ui = struct {
    cursor: Vec2,
    hover: ?usize,
    drag_from: ?usize,
    paused: bool,
};

pub const Scene = struct {
    vertices: []Vertex,
    len: usize = 0,

    pub fn items(s: *const Scene) []const Vertex {
        return s.vertices[0..s.len];
    }

    fn triangle(s: *Scene, a: Vec2, b: Vec2, c: Vec2, color: Color) void {
        if (s.len + 3 > s.vertices.len) return;
        for ([_]Vec2{ a, b, c }) |p| {
            s.vertices[s.len] = .{ .pos = p, .color = color };
            s.len += 1;
        }
    }

    fn quad(s: *Scene, a: Vec2, b: Vec2, c: Vec2, d: Vec2, color: Color) void {
        s.triangle(a, b, c, color);
        s.triangle(a, c, d, color);
    }

    fn disc(s: *Scene, center: Vec2, radius: f32, color: Color) void {
        const n = 40;
        for (0..n) |i| {
            const a0 = @as(f32, @floatFromInt(i)) / n * std.math.tau;
            const a1 = @as(f32, @floatFromInt(i + 1)) / n * std.math.tau;
            s.triangle(center, center + Vec2{ @cos(a0), @sin(a0) } * splat(radius), center + Vec2{ @cos(a1), @sin(a1) } * splat(radius), color);
        }
    }

    /// A rectangle centered on `center`, its long side along the unit vector `dir`.
    fn box(s: *Scene, center: Vec2, dir: Vec2, half_len: f32, half_width: f32, color: Color) void {
        const along = dir * splat(half_len);
        const across = Vec2{ -dir[1], dir[0] } * splat(half_width);
        s.quad(center - along - across, center + along - across, center + along + across, center - along + across, color);
    }

    /// A thick path with rounded ends and joints.
    fn polyline(s: *Scene, points: []const Vec2, width: f32, color: Color) void {
        for (1..points.len) |i| {
            const a = points[i - 1];
            const b = points[i];
            const len = sim.length(b - a);
            if (len < 0.01) continue;
            s.box((a + b) * splat(0.5), (b - a) / splat(len), len / 2, width / 2, color);
        }
        for (points) |p| s.disc(p, width / 2, color);
    }

    fn shape(s: *Scene, kind: sim.Shape, center: Vec2, size: f32, color: Color) void {
        switch (kind) {
            .circle => s.disc(center, size, color),
            .square => s.box(center, .{ 1, 0 }, size * 0.86, size * 0.86, color),
            .triangle => {
                const r = size * 1.25;
                const dx = r * @sqrt(3.0) / 2;
                const c = center + Vec2{ 0, r * 0.12 };
                s.triangle(c + Vec2{ 0, -r }, c + Vec2{ dx, r / 2 }, c + Vec2{ -dx, r / 2 }, color);
            },
        }
    }

    fn outlined(s: *Scene, kind: sim.Shape, center: Vec2, size: f32, stroke: f32) void {
        s.shape(kind, center, size, ink);
        // A triangle's inset along its edges is half its inset toward a corner.
        const inset = if (kind == .triangle) stroke * 1.6 else stroke;
        s.shape(kind, center, size - inset, paper);
    }

    /// Draws `value` in a 3x5 pixel font with its top-left corner at `origin`.
    fn number(s: *Scene, value: u32, origin: Vec2, pixel: f32, color: Color) void {
        const glyphs = [10][5]u3{
            .{ 7, 5, 5, 5, 7 }, .{ 2, 6, 2, 2, 7 }, .{ 7, 1, 7, 4, 7 }, .{ 7, 1, 7, 1, 7 }, .{ 5, 5, 7, 1, 1 },
            .{ 7, 4, 7, 1, 7 }, .{ 7, 4, 7, 5, 7 }, .{ 7, 1, 1, 1, 1 }, .{ 7, 5, 7, 5, 7 }, .{ 7, 5, 7, 1, 7 },
        };
        var buf: [10]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d}", .{value}) catch unreachable;
        for (text, 0..) |ch, i| {
            const glyph = glyphs[ch - '0'];
            for (glyph, 0..) |row, y| for (0..3) |x| {
                if (row & (@as(u3, 4) >> @intCast(x)) == 0) continue;
                const p = origin + Vec2{ @floatFromInt(i * 4 + x), @floatFromInt(y) } * splat(pixel);
                s.box(p + splat(pixel / 2), .{ 1, 0 }, pixel / 2, pixel / 2, color);
            };
        }
    }

    pub fn drawWorld(s: *Scene, w: *const sim.World, ui: Ui) void {
        s.len = 0;
        if (w.line) |line| s.polyline(line.route.slice(), line_width, line_color);

        if (ui.drag_from) |from| {
            const a = w.stations[from].pos;
            const target = if (ui.hover) |h| (if (h != from) w.stations[h].pos else ui.cursor) else ui.cursor;
            const preview = sim.Route.octilinear(a, target);
            s.polyline(preview.slice(), line_width, if (w.line == null) preview_color else faded);
        }

        for (w.stations[0..w.station_count], 0..) |*st, i| {
            // A red halo grows as the station fills up.
            const fill = @as(f32, @floatFromInt(st.waiting.len)) / sim.station_capacity;
            if (fill > 0.5) s.disc(st.pos, station_size + 30 * (fill - 0.5) * 2, crowded_color);

            const highlighted = ui.drag_from == i or (ui.hover == i and (ui.drag_from == null or w.line == null));
            s.outlined(st.shape, st.pos, if (highlighted) station_size + 4 else station_size, 5);
            for (st.waiting.slice(), 0..) |dest, n| {
                const col: f32 = @floatFromInt(n % 6);
                const row: f32 = @floatFromInt(n / 6);
                s.shape(dest, st.pos + Vec2{ 34 + col * 17, -30 - row * 17 }, 6, ink);
            }
        }

        if (w.trainPose()) |pose| {
            s.box(pose.pos, pose.dir, 26, 14, ink);
            const across = Vec2{ -pose.dir[1], pose.dir[0] };
            for (w.train.riders.slice(), 0..) |dest, n| {
                const along: f32 = @as(f32, @floatFromInt(n % 3)) - 1;
                const side: f32 = if (n < 3) -0.5 else 0.5;
                s.shape(dest, pose.pos + pose.dir * splat(along * 15) + across * splat(side * 13), 4.5, paper);
            }
        }

        // Score: delivered passengers, and below it in grey the passengers who gave up.
        s.disc(.{ 46, 52 }, 9, ink);
        s.number(w.delivered, .{ 68, 34 }, 7, ink);
        if (w.missed > 0) {
            s.disc(.{ 46, 90 }, 6, faded);
            s.number(w.missed, .{ 68, 82 }, 3.5, faded);
        }
        if (ui.paused) {
            s.box(.{ sim.world_size[0] - 58, 52 }, .{ 0, 1 }, 14, 4, ink);
            s.box(.{ sim.world_size[0] - 42, 52 }, .{ 0, 1 }, 14, 4, ink);
        }
    }
};
