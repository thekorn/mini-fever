//! Draws the world like a signal board after dark: a quiet navy landscape, a luminous route,
//! signage-style stations, and trains whose riders stay readable.
const std = @import("std");
const builtin = @import("builtin");
const sim = @import("sim.zig");
const Terrain = @import("Terrain.zig");
const Town = @import("Town.zig");
const Economy = @import("Economy.zig");
const font = @import("font.zig");
const atlas = @import("atlas.zig");
const Layer = @import("Layer.zig");
const Light = @import("Light.zig");
const endpoint = @import("endpoint.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const assert = std.debug.assert;
const Vec2 = sim.Vec2;
const splat = sim.splat;

const board = @import("board.zig");
pub const Vertex = board.Vertex;
pub const Color = board.Color;
pub const Camera = board.Camera;
pub const Ui = board.Ui;
pub const overMap = board.overMap;
pub const board_size = board.board_size;
pub const top_bar = board.top_bar;
pub const bottom_bar = board.bottom_bar;
pub const map_center = board.map_center;
const map_size = board.map_size;

pub fn rgb(hex: u24) Color {
    return .{
        @as(f32, @floatFromInt(hex >> 16)) / 255,
        @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255,
        @as(f32, @floatFromInt(hex & 0xff)) / 255,
        1,
    };
}

pub fn fade(color: Color, a: f32) Color {
    return .{ color[0], color[1], color[2], a };
}

// The Signal Board palette.
pub const background = rgb(0x112235);
const panel = rgb(0x0C1929);
const casing = rgb(0x091828);
const sea = rgb(0x1C4059);
const coast = rgb(0x31566A);
const contour = rgb(0x203447);
const blocks = [2]Color{ rgb(0x1A2E42), rgb(0x203449) };
const grid_dot = fade(rgb(0x45607A), 0.6);
const rule = rgb(0x273849);
const border = rgb(0x30455A);
const white = rgb(0xEDF6FF);
const muted = rgb(0x93ABC0);
const water_text = rgb(0x82B3CB);
const coral = rgb(0xFF7961);
const coral_light = rgb(0xFFB4A6);
pub const amber = rgb(0xFFC659);
pub const mint = rgb(0x63DFB0);
// Each line's color, the highlight along its core, and its name on the footer sign.
const line_colors = [sim.max_services]Color{ coral, rgb(0x59B4FF) };
const line_lights = [sim.max_services]Color{ coral_light, rgb(0xBFE1FF) };
const line_names = [sim.max_services][]const u8{ "Timber", "Tide" };

comptime {
    // The routes and the footer find the other line as `1 - selected`, and the opening hint
    // names T1 and T2.
    assert(sim.max_services == 2);
}

/// Station names, in the order the world creates its stations.
const station_names = [sim.max_stations][]const u8{
    "Pine End",   "Millbank", "Highmoor", "Ridge Mine", "Bay Factory",
    "Westport",   "Summit",   "Crown",    "Wells",      "Wind Gap",
    "Cape Light", "St Anne",  "Bay Head", "Mere",
};

fn stationName(i: usize) []const u8 {
    return if (i < station_names.len) station_names[i] else "";
}

const station_name_longest = longest(&station_names);

fn longest(comptime names: []const []const u8) []const u8 {
    var result: []const u8 = "";
    for (names) |name| {
        if (name.len > result.len) result = name;
    }
    return result;
}

/// Formats a figure or message into `buffer`. Every buffer here is sized for the longest text
/// it holds, so running out of room is a programmer error that safety builds report.
fn print(buffer: []u8, comptime format: []const u8, args: anytype) []const u8 {
    return std.mem.print(buffer, format, args) catch unreachable;
}

/// Room for any number up to a u64 balance.
const figure_len_max = std.fmt.count("{d}", .{std.math.maxInt(u64)});
/// Room for any one-part message on the bars, the longest being a shortfall with two figures.
const message_len_max = 96;
comptime {
    const figure = std.math.maxInt(u64);
    const shortfall = .{ "Track + train", figure, figure };
    assert(std.fmt.count("{s} costs {d} * Need {d} more", shortfall) <= message_len_max);
}

/// Whether releasing the current drag on station `to` builds track.
fn canEndAt(w: *const sim.World, ui: Ui, from: usize, to: usize) bool {
    if (ui.move_end) return endpoint.cost(w, &w.services[w.selected], from, to) != null;
    return w.canConnect(from, to);
}

/// Whether a drag from station `i` can build track somewhere.
fn canStartAt(w: *const sim.World, i: usize) bool {
    return network.canStartAt(w, i);
}

const station_size = 15;

/// How far a station's boards and labels reach from its center, so a station just off screen
/// still draws the parts that reach onto it.
const station_reach = Vec2{ 190, 120 };
/// How far beside a station its payments rise.
const amount_offset_x = 92;

/// A freight wagon hangs this far beside its train's middle, below a level train.
const wagon_offset = 33;
const wagon_half_height = 11;

/// How far a queue board stands from its station's center: above a city, and below a
/// workplace, clear of the wagon of a freight train stopped level beside it.
const queue_gap_city = station_size + 16;
const queue_gap_workplace = wagon_offset + wagon_half_height + 4;

/// Waiting riders stand in rows of this many on a station's queue board.
const queue_columns = 6;
/// Distance between neighboring riders on the queue board.
const queue_pitch = 15.0;

/// Half the size of the queue board for `count` waiting riders.
fn queueBoardHalfSize(count: usize) Vec2 {
    const columns: f32 = @floatFromInt(@min(count, queue_columns));
    const rows: f32 = @floatFromInt(@divCeil(count, queue_columns));
    return .{ 7 + columns * (queue_pitch / 2.0), 3.5 + rows * (queue_pitch / 2.0) };
}

comptime {
    // A full queue board with its border, on either side of its station, must stay inside the
    // reach that keeps it drawn near the screen edge, and clear of the payments beside it.
    const full = queueBoardHalfSize(sim.station_capacity);
    assert(queue_gap_city < queue_gap_workplace);
    assert(queue_gap_workplace + 2 * full[1] + 1.5 <= station_reach[1]);
    assert(full[0] + 1.5 < amount_offset_x);
}

const day_minutes = 24 * 60;
const clock_opening_minutes = 17 * 60 + 42;
comptime {
    assert(clock_opening_minutes < day_minutes);
}

/// Minutes past midnight on the service clock, which opens at 17:42 and runs 1.8 minutes a
/// second. The wrap happens in f64 so the clock keeps whole-minute precision in long games.
pub fn clockMinutes(elapsed: f64) u32 {
    assert(std.math.isFinite(elapsed));
    assert(elapsed >= 0);
    const run_minutes: u32 = @intFromFloat(@mod(@floor(elapsed * 1.8), day_minutes));
    assert(run_minutes < day_minutes);
    return (clock_opening_minutes + run_minutes) % day_minutes;
}

/// Phase in [0, 1) of the pulse around station `i`. The wrap happens in f64, before the
/// narrowing, so the pulse keeps animating smoothly however long the game runs.
pub fn pulsePhase(elapsed: f64, i: usize) f32 {
    assert(std.math.isFinite(elapsed));
    assert(elapsed >= 0);
    const phase: f32 = @floatCast(@mod(elapsed * 0.6 + @as(f64, @floatFromInt(i)) * 0.5, 1));
    // Rounding to f32 can carry a phase just below one up to exactly one.
    return if (phase < 1) phase else 0;
}

/// Riders sit in rows of this many behind the cab, one row on each side of the train.
const rider_columns = 3;
const rider_rows = 2;
/// Distance between neighboring riders along the train.
const rider_pitch = 12.0;

comptime {
    // Every rider has a seat of its own.
    assert(sim.train_capacity <= rider_columns * rider_rows);
    // The last seat in a row, at its rider's widest, stays behind the cab's stripe at 23.5.
    assert(-16 + (rider_columns - 1) * rider_pitch + 5 < 23.5 - 1.8);
}

const Align = enum { left, center, right };

const TextStyle = struct {
    size: f32,
    color: Color = white,
    bold: bool = false,
    tracking: f32 = 0.6,
    @"align": Align = .left,
    /// Draws a background-colored outline first, so text reads over lines and blocks.
    halo: bool = false,
};

/// A message on the footer and the color that says whether the player can go ahead.
const Status = struct {
    text: []const u8,
    color: Color,
};

pub const Scene = struct {
    vertices: []Vertex,
    /// The browser only consumes flat triangles and keeps the stroke font.
    lettering: ?*Layer = null,
    camera: Camera = .{},
    len: usize = 0,
    /// Depth of the current shape; each shape is drawn slightly closer than the last.
    z: f32 = 1,

    pub fn items(s: *const Scene) []const Vertex {
        return s.vertices[0..s.len];
    }

    /// Starts a new shape in front of everything drawn so far.
    fn layer(s: *Scene) void {
        s.z -= board.layer_depth_step;
    }

    /// Whether `count` more vertices fit. A full buffer means the frame outgrew its storage:
    /// safety builds stop there, and other builds drop the shape so writes stay in bounds.
    fn reserve(s: *const Scene, count: usize) bool {
        if (s.len + count <= s.vertices.len) return true;
        // Not an assert: in unsafe builds an assert would let the compiler drop the check.
        if (builtin.mode.runtimeSafety()) {
            std.debug.panic("scene needs more than {d} vertices", .{s.vertices.len});
        }
        return false;
    }

    fn triangle(s: *Scene, a: Vec2, b: Vec2, c: Vec2, color: Color) void {
        if (!s.reserve(3)) return;
        for ([_]Vec2{ a, b, c }) |point| {
            const projected = s.camera.project(point);
            s.vertices[s.len] = .{ .pos = .{ projected[0], projected[1], s.z }, .color = color };
            s.len += 1;
        }
    }

    fn rawBox(
        s: *Scene,
        center: Vec2,
        dir: Vec2,
        half_len: f32,
        half_width: f32,
        color: Color,
    ) void {
        const along = dir * splat(half_len);
        const across = Vec2{ -dir[1], dir[0] } * splat(half_width);
        const back = center - along;
        const front = center + along;
        s.triangle(back - across, front - across, front + across, color);
        s.triangle(back - across, front + across, back + across, color);
    }

    fn rawDisc(s: *Scene, center: Vec2, radius: f32, color: Color) void {
        const segment_count: usize = @intFromFloat(std.math.clamp(@ceil(radius * 1.2) + 6, 8, 64));
        const step = std.math.tau / @as(f32, @floatFromInt(segment_count));
        for (0..segment_count) |segment| {
            const angle_start = @as(f32, @floatFromInt(segment)) * step;
            const angle_end = angle_start + step;
            const rim_start = center + Vec2{ @cos(angle_start), @sin(angle_start) } * splat(radius);
            const rim_end = center + Vec2{ @cos(angle_end), @sin(angle_end) } * splat(radius);
            s.triangle(center, rim_start, rim_end, color);
        }
    }

    /// A thick path; round joints and ends when `round` is set.
    fn rawPolyline(s: *Scene, points: []const Vec2, width: f32, color: Color, round: bool) void {
        for (1..points.len) |i| {
            const a = points[i - 1];
            const b = points[i];
            const len = sim.length(b - a);
            if (len < 0.01) continue;
            s.rawBox((a + b) * splat(0.5), (b - a) / splat(len), len / 2, width / 2, color);
        }
        if (round) for (points) |p| s.rawDisc(p, width / 2, color);
    }

    pub fn polyline(s: *Scene, points: []const Vec2, width: f32, color: Color) void {
        s.layer();
        s.rawPolyline(points, width, color, true);
    }

    pub fn disc(s: *Scene, center: Vec2, radius: f32, color: Color) void {
        s.layer();
        s.rawDisc(center, radius, color);
    }

    pub fn box(
        s: *Scene,
        center: Vec2,
        dir: Vec2,
        half_len: f32,
        half_width: f32,
        color: Color,
    ) void {
        s.layer();
        s.rawBox(center, dir, half_len, half_width, color);
    }

    /// A convex polygon, filled as a fan from its first point.
    pub fn polygon(s: *Scene, points: []const Vec2, color: Color) void {
        s.layer();
        for (2..points.len) |i| s.triangle(points[0], points[i - 1], points[i], color);
    }

    /// A rectangle with colors clockwise from the top left.
    pub fn gradient(s: *Scene, min: Vec2, size: Vec2, colors: [4]Color) void {
        // Reserve both triangles up front, so the corner colors below always have six vertices.
        if (!s.reserve(6)) return;
        const max = min + size;
        const start = s.len;
        s.polygon(&.{ min, .{ max[0], min[1] }, max, .{ min[0], max[1] } }, colors[0]);
        for (s.vertices[start..s.len], [_]usize{ 0, 1, 2, 0, 2, 3 }) |*v, i| v.color = colors[i];
    }

    fn orientation(a: Vec2, b: Vec2, c: Vec2) f32 {
        return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
    }

    /// Clip ears from a simple clockwise outline in screen coordinates.
    pub fn concave(s: *Scene, outline: []const Vec2, color: Color) void {
        var storage: [64]Vec2 = undefined;
        var points = storage[0..outline.len];
        @memcpy(points, outline);
        s.layer();
        while (points.len > 3) {
            const n = points.len;
            next: for (points, 0..) |b, i| {
                const a = points[(i + n - 1) % n];
                const c = points[(i + 1) % n];
                if (orientation(a, b, c) <= 0) continue;
                for (points, 0..) |p, j| {
                    if (j == i or j == (i + n - 1) % n or j == (i + 1) % n) continue;
                    const inside = orientation(a, b, p) >= 0 and orientation(b, c, p) >= 0 and
                        orientation(c, a, p) >= 0;
                    if (inside) continue :next;
                }
                s.triangle(a, b, c, color);
                std.mem.copyForwards(Vec2, points[i .. n - 1], points[i + 1 ..]);
                points = points[0 .. n - 1];
                break;
            } else return;
        }
        s.triangle(points[0], points[1], points[2], color);
    }

    /// A rounded rectangle centered on `center` with its long side along the unit vector `dir`.
    pub fn roundRect(
        s: *Scene,
        center: Vec2,
        dir: Vec2,
        half_len: f32,
        half_width: f32,
        radius: f32,
        color: Color,
    ) void {
        const r = @min(radius, @min(half_len, half_width));
        const across = Vec2{ -dir[1], dir[0] };
        const corners = [4][2]f32{ .{ 1, 1 }, .{ -1, 1 }, .{ -1, -1 }, .{ 1, -1 } };
        var points: [4 * 6]Vec2 = undefined;
        for (corners, 0..) |corner, ci| {
            const base = std.math.pi / 2.0 * @as(f32, @floatFromInt(ci));
            const local = Vec2{ corner[0] * (half_len - r), corner[1] * (half_width - r) };
            for (0..6) |k| {
                const a = base + std.math.pi / 2.0 * @as(f32, @floatFromInt(k)) / 5;
                const p = local + Vec2{ @cos(a), @sin(a) } * splat(r);
                points[ci * 6 + k] = center + dir * splat(p[0]) + across * splat(p[1]);
            }
        }
        s.polygon(&points, color);
    }

    fn shape(s: *Scene, kind: sim.Shape, center: Vec2, size: f32, color: Color) void {
        switch (kind) {
            .mine => s.box(center, .{ 0.7071, 0.7071 }, size * 0.84, size * 0.84, color),
            .factory => s.roundRect(center, .{ 1, 0 }, size * 1.26, size, size * 0.36, color),
            .circle => s.disc(center, size, color),
            .square => s.roundRect(center, .{ 1, 0 }, size * 0.86, size * 0.86, size * 0.22, color),
            .triangle => {
                const r = size * 1.25;
                const dx = r * @sqrt(3.0) / 2;
                const middle = center + Vec2{ 0, r * 0.12 };
                const points = [_]Vec2{
                    middle + Vec2{ 0, -r },
                    middle + Vec2{ dx, r / 2 },
                    middle + Vec2{ -dx, r / 2 },
                };
                s.polygon(&points, color);
            },
        }
    }

    fn run(batch: *Layer, str: []const u8, style: TextStyle) Layer.Text {
        return .{
            .face = &batch.data.faces[@intFromBool(style.bold)],
            .bytes = str,
            .scale = style.size / atlas.cap_height,
            .tracking = style.tracking,
        };
    }

    pub fn textWidth(s: *const Scene, str: []const u8, style: TextStyle) f32 {
        if (s.lettering) |batch| return run(batch, str, style).layout(null);
        return font.measure(str, style.tracking) * style.size / font.cap_height;
    }

    pub fn icon(s: *Scene, id: atlas.Icon, center: Vec2, side: f32, color: Color) void {
        const batch = s.lettering.?;
        const region = batch.data.icons[@backingInt(id)];
        s.layer();
        batch.quad(region, .{
            .origin = s.camera.project(center - splat(side / 2)),
            .scale = side * s.camera.zoom / @as(f32, @floatFromInt(region.w)),
            .z = s.z,
            .color = color,
        });
    }

    /// The cap line is at `top`; `x` is the left, center, or right edge.
    pub fn text(s: *Scene, str: []const u8, x: f32, top: f32, style: TextStyle) void {
        if (s.lettering) |batch| {
            var line = run(batch, str, style);
            const left = switch (style.@"align") {
                .left => x,
                .center => x - line.layout(null) / 2,
                .right => x - line.layout(null),
            };
            const origin = s.camera.project(.{ left, top });
            line.scale *= s.camera.zoom;
            s.layer();
            if (style.halo) {
                _ = line.layout(.{
                    .layer = batch,
                    .origin = origin,
                    .z = s.z,
                    .color = fade(background, style.color[3]),
                    .halo = true,
                });
            }
            _ = line.layout(.{
                .layer = batch,
                .origin = origin,
                .z = s.z,
                .color = style.color,
                .halo = false,
            });
            return;
        }
        if (style.halo) {
            var under = style;
            under.halo = false;
            under.color = fade(background, style.color[3]);
            s.strokeText(str, x, top, under, 2.4);
        }
        s.strokeText(str, x, top, style, 1);
    }

    fn strokeText(s: *Scene, str: []const u8, x: f32, top: f32, style: TextStyle, widen: f32) void {
        s.layer();
        const scale = style.size / font.cap_height;
        const width = style.size * (if (style.bold) @as(f32, 0.19) else 0.13) * widen;
        var pen = switch (style.@"align") {
            .left => x,
            .center => x - font.measure(str, style.tracking) * scale / 2,
            .right => x - font.measure(str, style.tracking) * scale,
        };
        for (str) |char| {
            const glyph = font.glyph(char);
            for (glyph.strokes[0..glyph.count], glyph.lens[0..glyph.count]) |*stroke, stroke_len| {
                var points: [font.max_points]Vec2 = undefined;
                for (stroke[0..stroke_len], points[0..stroke_len]) |source, *point| {
                    point.* = Vec2{ pen, top } + Vec2{ source[0], source[1] } * splat(scale);
                }
                s.rawPolyline(points[0..stroke_len], width, style.color, true);
            }
            pen += (font.advance(char) + style.tracking) * scale;
        }
    }

    /// Draws the map in world space under `camera`, then the amounts and bars in board space.
    pub fn drawWorld(s: *Scene, w: *const sim.World, ui: Ui, camera: Camera) void {
        s.len = 0;
        if (s.lettering) |batch| batch.len = 0;
        s.z = 1;
        s.camera = camera;
        s.drawLandscape(w);
        s.drawRoutes(w);
        if (ui.drag_from) |from| s.drawDragPreview(w, ui, from);
        s.drawStations(w, ui);
        for (&w.services, line_colors) |*service, color| {
            for (0..service.train_count) |k| s.drawTrain(service, k, color);
        }
        s.camera = .{};
        s.drawAmounts(w, camera);
        s.drawHeader(w, ui);
        s.drawFooter(w, ui);
    }

    /// The other line first, so the selected one stays on top where they cross.
    fn drawRoutes(s: *Scene, w: *const sim.World) void {
        for ([_]usize{ 1 - w.selected, w.selected }) |index| {
            const line = w.services[index].line orelse continue;
            const route = line.route.slice();
            const color = line_colors[index];
            // Only the selected route glows: wide and faint, a navy casing, then the bright core.
            if (index == w.selected) {
                s.polyline(route, 46, fade(color, 0.05));
                s.polyline(route, 30, fade(color, 0.08));
            }
            s.polyline(route, 19, background);
            s.polyline(route, 10, color);
            s.polyline(route, 2.5, fade(line_lights[index], 0.8));
        }
    }

    /// The track a drag from station `from` would build, dimmed where it cannot.
    fn drawDragPreview(s: *Scene, w: *const sim.World, ui: Ui, from: usize) void {
        assert(ui.drag_from == from);
        // A moved end is redrawn from the stop before it.
        const origin = if (ui.move_end)
            endpoint.anchor(&w.services[w.selected], from) orelse from
        else
            from;
        var target = ui.cursor;
        if (ui.hover) |hover| {
            if (hover != from) target = w.stations[hover].pos;
        }
        const preview = sim.Route.octilinear(w.stations[origin].pos, target);
        const valid = if (ui.hover) |hover|
            canEndAt(w, ui, from, hover) or hover == from
        else
            ui.move_end or canStartAt(w, from);
        const preview_color = if (valid)
            fade(line_colors[w.selected], 0.55)
        else
            fade(muted, 0.35);
        s.polyline(preview.slice(), 10, preview_color);
    }

    /// Draws the stations on screen, and those just off it whose boards and labels reach in.
    fn drawStations(s: *Scene, w: *const sim.World, ui: Ui) void {
        const camera = s.camera;
        const margin = station_reach * splat(@max(0.75, camera.zoom));
        for (w.stations[0..w.station_count], 0..) |*st, i| {
            const distance = @abs(camera.project(st.pos) - map_center);
            if (@reduce(.Or, distance > map_size * splat(0.5) + margin)) continue;
            s.drawStation(w, st, i, ui);
        }
    }

    /// Recent payments rise beside each station in board space, to stay legible at every
    /// zoom and clear of queues and workplace boards.
    fn drawAmounts(s: *Scene, w: *const sim.World, camera: Camera) void {
        assert(s.camera.zoom == 1);
        for (w.stations[0..w.station_count]) |*st| {
            const p = camera.project(st.pos);
            if (!overMap(p)) continue;
            const side: f32 = if (p[0] > map_center[0]) -1 else 1;
            const x = p[0] + side * amount_offset_x;
            const offset: f32 = if (st.shape.city() and p[1] > top_bar + 120) -26 else 64;
            const y = @min(p[1] + offset, board_size[1] - bottom_bar - 20);
            var next_y = y;
            for (st.transactions) |transaction| {
                // Subtract the absolute f64 timestamps first; only the short age narrows.
                const age_f64 = w.elapsed - transaction.time;
                assert(age_f64 >= 0);
                if (transaction.amount == 0 or age_f64 >= 1.2) break;
                const age: f32 = @floatCast(age_f64);
                var buffer: [figure_len_max + 1]u8 = undefined;
                const spent = transaction.amount < 0;
                const sign = if (spent) "-" else "+";
                const amount = print(&buffer, "{s}{d}", .{ sign, @abs(transaction.amount) });
                const color = fade(if (spent) coral else mint, @min(1, (1.2 - age) / 0.4));
                const top = @min(next_y, y - age * 78);
                s.text(amount, x, top, .{
                    .size = 14,
                    .bold = true,
                    .color = color,
                    .@"align" = .center,
                    .halo = true,
                });
                next_y = top - 22;
            }
        }
    }

    // Join edge midpoints around each run of wet corners. Opposite corners form
    // separate triangles, so a narrow land bridge stays open between two lakes.
    fn drawWater(s: *Scene, land: *const Terrain) void {
        s.layer();
        for (0..Terrain.rows - 1) |y| {
            for (0..Terrain.cols - 1) |x| {
                const i = y * Terrain.cols + x;
                const corners = [_]usize{ i, i + 1, i + Terrain.cols + 1, i + Terrain.cols };
                const dry = for (corners, 0..) |corner, k| {
                    if (!land.water[corner]) break k;
                } else {
                    const half_step = Terrain.step / 2;
                    const cell_center = Terrain.position(i) + splat(half_step);
                    s.rawBox(cell_center, .{ 1, 0 }, half_step, half_step, sea);
                    continue;
                };
                var polygon_points: [5]Vec2 = undefined;
                var n: usize = 0;
                for (dry..dry + 4) |k| {
                    const a = corners[k % 4];
                    const b = corners[(k + 1) % 4];
                    if (land.water[a] != land.water[b]) {
                        const shore = (Terrain.position(a) + Terrain.position(b)) * splat(0.5);
                        polygon_points[n] = shore;
                        n += 1;
                    }
                    if (land.water[b]) {
                        polygon_points[n] = Terrain.position(b);
                        n += 1;
                    } else if (n > 0) {
                        s.polygon(polygon_points[0..n], sea);
                        s.polyline(&.{ polygon_points[0], polygon_points[n - 1] }, 2, coast);
                        n = 0;
                    }
                }
            }
        }
        for (land.rivers[0..land.river_count], 0..) |*river, i| {
            const river_width: f32 = if (i < 2) 22 else 14;
            s.polyline(river.slice(), river_width, sea);
        }
    }

    fn drawLandscape(s: *Scene, w: *const sim.World) void {
        s.drawWater(&w.terrain);

        // Faint contour lines on the high ground.
        for (w.terrain.hills[0..w.terrain.hill_count]) |hill| {
            s.layer();
            for (0..7) |ring| {
                var points: [49]Vec2 = undefined;
                for (&points, 0..) |*p, j| {
                    const a = @as(f32, @floatFromInt(j)) / 48 * std.math.tau;
                    const ring_radius = 16 + @as(f32, @floatFromInt(ring)) * 13;
                    const wobble = 1 + 0.13 * @sin(a * 3 + hill[0]) + 0.06 * @cos(a * 5);
                    const r = ring_radius * wobble;
                    p.* = hill + Vec2{ @cos(a) * r * 1.5, @sin(a) * r };
                }
                s.rawPolyline(&points, 1.3, contour, false);
            }
        }

        // Low town blocks around each station, laid out with the world.
        std.debug.assert(w.town.station_count == w.station_count);
        for (0..w.station_count) |i| {
            const dir = Town.direction(i);
            s.layer();
            for (w.town.stationBlocks(i)) |block| {
                const shade = blocks[@intFromBool(block.dark)];
                s.rawBox(block.pos, dir, block.size[0] / 2, block.size[1] / 2, shade);
            }
        }

        // Only tessellate visible dots and thin the grid at regional scale.
        s.layer();
        const map_bottom_right = Vec2{ board_size[0], board_size[1] - bottom_bar };
        const visible_min = @max(sim.world_min, s.camera.unproject(.{ 0, top_bar }));
        const world_max = sim.world_min + sim.world_size;
        const visible_max = @min(world_max, s.camera.unproject(map_bottom_right));
        const step: f32 = if (s.camera.zoom < 0.4) 72 else if (s.camera.zoom < 0.75) 48 else 24;
        const radius = @max(1, 0.65 / s.camera.zoom);
        var x = sim.world_min[0] + 12;
        while (x < visible_max[0]) : (x += step) {
            if (x < visible_min[0]) continue;
            var y = sim.world_min[1] + 12;
            while (y < visible_max[1]) : (y += step) {
                if (y >= visible_min[1]) s.rawBox(.{ x, y }, .{ 1, 0 }, radius, radius, grid_dot);
            }
        }
        const overview = s.camera.zoom < 0.75;
        if (w.terrain.sound) |sound| {
            s.strokeText("Rill Sound", sound[0], sound[1], .{
                .size = if (overview) 29 else 9,
                .color = water_text,
                .tracking = if (overview) 10 else 3.2,
                .@"align" = .center,
                .bold = true,
            }, 1);
        }
    }

    fn drawStation(s: *Scene, w: *const sim.World, st: *const sim.Station, i: usize, ui: Ui) void {
        const camera = s.camera;
        defer s.camera = camera;
        // Zoomed out, a station keeps its smallest legible size around its place on the map.
        const overview = camera.zoom < 0.75;
        if (overview) {
            s.camera.zoom = 0.75;
            s.camera.offset = camera.project(st.pos) - st.pos * splat(s.camera.zoom);
        }
        s.drawStationHalos(w, st, i, ui);
        s.drawStationMark(w, st, i);

        const name = stationName(i);
        const label: TextStyle = .{
            .size = if (!overview) 14 else if (s.lettering != null) 11 else 9,
            .bold = true,
            .tracking = 0.9,
            .@"align" = .center,
            .halo = true,
        };
        const name_y = if (overview or st.shape.city())
            st.pos[1] + station_size + 14
        else
            st.pos[1] - 43;
        s.text(name, st.pos[0], name_y, label);
        if (overview) return;
        const chips_left = st.pos[0] + s.textWidth(name, label) / 2 + 24;
        s.drawLineChips(w, i, .{ chips_left, name_y + 7 });
        if (st.shape.city()) {
            s.drawGoodsReceived(st);
        } else {
            s.drawWorkplaceBoard(w.industry, st.pos, st.shape == .mine);
        }
        s.drawQueueBoard(st);
    }

    /// The invitation, town light, crowding, and drag highlight behind a station.
    fn drawStationHalos(
        s: *Scene,
        w: *const sim.World,
        st: *const sim.Station,
        i: usize,
        ui: Ui,
    ) void {
        const r: f32 = station_size;
        const on_line = w.served(i);
        // Stations no line reaches yet pulse outward to invite a drag.
        if (!on_line and ui.drag_from == null) {
            const phase = pulsePhase(w.elapsed, i);
            s.layer();
            var ring: [41]Vec2 = undefined;
            for (&ring, 0..) |*p, k| {
                const a = @as(f32, @floatFromInt(k)) / 40 * std.math.tau;
                p.* = st.pos + Vec2{ @cos(a), @sin(a) } * splat(r + 8 + phase * 22);
            }
            s.rawPolyline(&ring, 2, fade(white, 0.4 * (1 - phase)), true);
        }

        // A town's light widens with its level, under the warning halo of a full board.
        if (st.light.glow()) |g| {
            s.disc(st.pos, r + g.width * 1.6, fade(amber, g.alpha * 0.45));
            s.disc(st.pos, r + g.width, fade(amber, g.alpha));
        }
        const fill = @as(f32, @floatFromInt(st.waiting.len)) / sim.station_capacity;
        if (fill > 0.5) s.disc(st.pos, r + 6 + 34 * (fill - 0.5), fade(coral, 0.16));
        const target = if (ui.drag_from) |from| canEndAt(w, ui, from, i) else canStartAt(w, i);
        const highlighted = ui.drag_from == i or (ui.hover == i and target);
        if (highlighted) {
            s.disc(st.pos, r + 17, fade(white, 0.08));
            s.disc(st.pos, r + 10, fade(white, 0.12));
        }
    }

    /// The station's shape in its casing, with what it makes or wants inside.
    fn drawStationMark(s: *Scene, w: *const sim.World, st: *const sim.Station, i: usize) void {
        const r: f32 = station_size;
        // The station both lines share wears a second ring, like a transfer on a network map.
        if (network.interchange(w) == i) {
            s.disc(st.pos, r + 11, white);
            s.disc(st.pos, r + 8, casing);
        }
        s.shape(st.shape, st.pos, r + 3.5, casing);
        s.shape(st.shape, st.pos, r, white);
        s.shape(st.shape, st.pos, r * 0.58, casing);
        switch (st.shape) {
            .mine => s.shape(.mine, st.pos, 5, amber),
            .factory => if (w.industry.making()) {
                s.drawFactoryGears(st.pos, w.industry.factory_time);
            } else {
                s.loadIcon(.goods, st.pos);
            },
            .square => s.roundRect(st.pos, .{ 1, 0 }, r * 0.3, r * 0.3, 1.5, coral),
            else => s.shape(st.shape, st.pos, r * 0.24, white),
        }
    }

    /// A chip from `left` on for each line that stops at station `i`, like the signs on the
    /// platform.
    fn drawLineChips(s: *Scene, w: *const sim.World, i: usize, left: Vec2) void {
        const chip_style: TextStyle = .{
            .size = 9,
            .color = background,
            .bold = true,
            .@"align" = .center,
        };
        var chip = left;
        for (network.labels, line_colors, 0..) |tag, color, index| {
            if (!network.serves(w, index, i)) continue;
            s.roundRect(chip, .{ 1, 0 }, 14, 9, 4, color);
            s.strokeText(tag, chip[0], chip[1] - 4.5, chip_style, 1);
            chip[0] += 33;
        }
    }

    /// The board above a mine or the factory: its recipe, its stock, and what it is doing.
    fn drawWorkplaceBoard(s: *Scene, industry: Economy, pos: Vec2, mine: bool) void {
        const top = Vec2{ pos[0], pos[1] - 106 };
        const color = if (mine) amber else mint;
        const recipe = if (mine) "Worker > Ore" else "Worker + Ore > Goods";
        const half: f32 = if (mine) 112 else 180;
        const active = if (mine) industry.miners > 0 else industry.making();
        const frame_center = top + Vec2{ 0, 23 };
        s.roundRect(frame_center, .{ 1, 0 }, half + 1, 32, 7, if (active) color else border);
        s.roundRect(frame_center, .{ 1, 0 }, half, 31, 6, panel);
        const recipe_style: TextStyle = .{
            .size = 11,
            .color = color,
            .bold = true,
            .@"align" = .center,
        };
        s.text(recipe, top[0], top[1], recipe_style);
        var buffer: [message_len_max]u8 = undefined;
        const stock = if (mine)
            print(&buffer, "Mined {d}  /  Stock {d}/{d}", .{
                industry.mined,
                industry.ore,
                Economy.capacity,
            })
        else
            print(&buffer, "Workers {d}  Ore {d}  Made {d}  Stock {d}/{d}", .{
                industry.workers,
                industry.factory_ore,
                industry.made,
                industry.goods,
                Economy.capacity,
            });
        s.text(stock, top[0], top[1] + 19, .{ .size = 9, .@"align" = .center });
        if (active) {
            s.drawWorkplaceProgress(industry, mine, top, half);
        } else {
            const status = workplaceStatus(industry, mine);
            const status_style: TextStyle = .{ .size = 9, .color = muted, .@"align" = .center };
            s.text(status, top[0], top[1] + 36, status_style);
        }
    }

    /// The running job on a workplace board, with a bar and the seconds it has left.
    fn drawWorkplaceProgress(
        s: *Scene,
        industry: Economy,
        mine: bool,
        top: Vec2,
        half: f32,
    ) void {
        const x = top[0];
        const y = top[1];
        const color = if (mine) amber else mint;
        const duration: f32 = if (mine) Economy.mine_seconds else Economy.factory_seconds;
        const elapsed = if (mine) industry.mining_time else industry.factory_time;
        const seconds_left: u8 = @intFromFloat(@ceil(duration - elapsed));
        var buffer: [figure_len_max + "s".len]u8 = undefined;
        const remaining = print(&buffer, "{d}s", .{seconds_left});
        const action = if (mine) "Mining" else "Making goods";
        const style: TextStyle = .{ .size = 9, .bold = true, .color = color };
        const left = x - half + 14;
        const start = left + s.textWidth(action, style) + 12;
        const width = x + half - 46 - start;
        s.text(action, left, y + 36, style);
        s.text(remaining, x + half - 34, y + 36, style);
        s.box(.{ start + width / 2, y + 40 }, .{ 1, 0 }, width / 2, 3, border);
        const progress = width * elapsed / duration;
        s.box(.{ start + progress / 2, y + 40 }, .{ 1, 0 }, progress / 2, 3, color);
    }

    /// Why an idle workplace is waiting.
    fn workplaceStatus(industry: Economy, mine: bool) []const u8 {
        const stock_full = if (mine)
            industry.ore == Economy.capacity
        else
            industry.goods == Economy.capacity;
        if (stock_full) return "Stock full";
        if (mine or industry.workers == 0) return "Needs worker";
        return "Needs ore";
    }

    /// What a city sends out and has received, under its name.
    fn drawGoodsReceived(s: *Scene, st: *const sim.Station) void {
        assert(st.shape.city());
        var buffer: [message_len_max]u8 = undefined;
        const city = print(&buffer, "Workers out  /  {d} goods in", .{st.goods_received});
        s.text(city, st.pos[0], st.pos[1] + 56, .{
            .size = if (s.lettering != null) 9 else 8,
            .color = if (st.goods_received > 0) mint else muted,
            .@"align" = .center,
            .halo = true,
        });
    }

    /// Waiting passengers stand on a platform board above a city. Riders changing trains at a
    /// mine or the factory stand below it instead, since its name and board fill the space above.
    fn drawQueueBoard(s: *Scene, st: *const sim.Station) void {
        const n = st.waiting.len;
        if (n == 0) return;
        assert(n <= sim.station_capacity);
        const half_size = queueBoardHalfSize(n);
        const half_len = half_size[0];
        const half_height = half_size[1];
        const center = if (st.shape.city())
            st.pos - Vec2{ 0, queue_gap_city + half_height }
        else
            st.pos + Vec2{ 0, queue_gap_workplace + half_height };
        const edge = if (n >= sim.station_capacity - 1) coral else if (n >= 8) amber else border;
        s.roundRect(center, .{ 1, 0 }, half_len + 1.5, half_height + 1.5, 7, edge);
        s.roundRect(center, .{ 1, 0 }, half_len, half_height, 6, panel);
        const first = center - Vec2{ half_len - 14.5, half_height - 11 };
        for (st.waiting.slice(), 0..) |dest, k| {
            const col: f32 = @floatFromInt(k % queue_columns);
            const row: f32 = @floatFromInt(k / queue_columns);
            s.shape(dest, first + Vec2{ col * queue_pitch, row * queue_pitch }, 5, white);
        }
    }

    fn drawFactoryGears(s: *Scene, p: Vec2, elapsed: f32) void {
        const turn = std.math.tau * elapsed / Economy.factory_seconds;
        s.shape(.factory, p, 21, fade(mint, 0.18 + 0.08 * @sin(3 * turn)));
        s.shape(.factory, p, station_size, mint);
        s.shape(.factory, p, 12.5, casing);

        // Offset the second wheel by half a tooth so the teeth mesh as they turn.
        const pitch: f32 = std.math.tau / 8.0;
        for ([_]f32{ -7, 7 }, [_]f32{ turn, pitch / 2 - turn }) |x, angle| {
            const hub = p + Vec2{ x, 0 };
            const color = if (x < 0) white else mint;
            s.disc(hub, 5.6, color);
            for (0..8) |i| {
                const a = angle + @as(f32, @floatFromInt(i)) * pitch;
                const dir = Vec2{ @cos(a), @sin(a) };
                s.box(hub + dir * splat(6), dir, 1.9, 1.2, color);
            }
            s.disc(hub, 2.5, casing);
        }
    }

    fn loadIcon(s: *Scene, load: Economy.Load, p: Vec2) void {
        switch (load) {
            .miner, .maker => {
                s.disc(p - Vec2{ 0, 3 }, 2.8, white);
                s.roundRect(p + Vec2{ 0, 3 }, .{ 1, 0 }, 4.6, 2.4, 2, white);
            },
            .ore => s.shape(.mine, p, 5, amber),
            .goods => {
                s.box(p, .{ 1, 0 }, 5.5, 4.5, mint);
                s.box(p, .{ 1, 0 }, 0.8, 4.5, casing);
            },
        }
    }

    fn drawTrain(s: *Scene, service: *const sim.Service, index: usize, color: Color) void {
        const line = &(service.line orelse return);
        const t = service.trains[index];
        const pose = line.route.sample(t.dist);
        // A moving train faces where it goes; a stopped one the way it leaves next.
        const front = if (t.dir > 0) pose.dir else -pose.dir;
        const across = Vec2{ -front[1], front[0] };

        s.roundRect(pose.pos, front, 42, 24, 16, fade(white, 0.06));
        s.roundRect(pose.pos, front, 34.5, 16.5, 8, casing);
        // A train waiting for its running cost goes dark inside an amber outline.
        const parked = t.cost.parked();
        s.roundRect(pose.pos, front, 32, 14, 6.5, if (parked) amber else white);
        s.roundRect(pose.pos, front, 29.5, 11.5, 4.5, if (parked) border else color);
        s.box(pose.pos + front * splat(23.5), front, 1.8, 9, casing);
        // Riders sit in two rows behind the cab, in the shape of where they are going.
        for (t.riders.slice(), 0..) |dest, k| {
            const row = k / rider_columns;
            assert(row < rider_rows);
            const along = -16 + @as(f32, @floatFromInt(k % rider_columns)) * rider_pitch;
            const side: f32 = if (row == 0) -4.6 else 4.6;
            s.shape(dest, pose.pos + front * splat(along) + across * splat(side), 4, background);
        }
        if (t.wagon.count() > 0) {
            const half = @as(f32, @floatFromInt(t.wagon.count())) * 8;
            const side = if (pose.dir[0] < 0) pose.dir else -pose.dir;
            const reach = wagon_offset + half * @abs(front[1]);
            const center = pose.pos + Vec2{ side[1], -side[0] } * splat(reach);
            s.roundRect(center, .{ 1, 0 }, half + 5, wagon_half_height, 6, white);
            s.roundRect(center, .{ 1, 0 }, half + 3, wagon_half_height - 2, 4, casing);
            var loads = t.wagon.iterator();
            var offset = 8 - half;
            while (loads.next()) |load| : (offset += 16) {
                s.loadIcon(load, center + Vec2{ offset, 0 });
            }
        }
    }

    fn drawBrand(s: *Scene) void {
        // Little Local, with slightly heavier face strokes at HUD size.
        for ([_]f32{ 2, 0 }) |dy| {
            const paper = if (dy == 0) white else casing;
            s.box(.{ 36, 13 + dy }, .{ 1, 0 }, 4, 3, if (dy == 0) amber else casing);
            const base = [_]Vec2{
                .{ 26, 38 + dy },
                .{ 46, 38 + dy },
                .{ 50, 44 + dy },
                .{ 22, 44 + dy },
            };
            s.polygon(&base, paper);
            s.roundRect(.{ 36, 26 + dy }, .{ 1, 0 }, 14, 12, 8, paper);
            s.roundRect(.{ 36, 34 + dy }, .{ 1, 0 }, 14, 6, 6, if (dy == 0) coral else casing);
            s.box(.{ 36, 31 + dy }, .{ 1, 0 }, 14, 3, if (dy == 0) coral else casing);
            s.drawLettering(dy);
        }
        s.polygon(&.{ .{ 28, 43 }, .{ 44, 43 }, .{ 46, 46 }, .{ 26, 46 } }, panel);
        s.roundRect(.{ 36, 23 }, .{ 1, 0 }, 10.5, 4, 4, background);
        s.box(.{ 36, 25 }, .{ 1, 0 }, 10.5, 2, background);
        for ([_]f32{ -1, 1 }) |side| {
            const x = 36 + side * 5;
            s.polyline(&.{ .{ x - 1.8, 24 }, .{ x, 22.5 }, .{ x + 1.8, 24 } }, 1.6, white);
            s.disc(.{ 36 + side * 8, 34 }, 2.3, amber);
        }
        s.polyline(&.{ .{ 33, 34 }, .{ 35, 35.6 }, .{ 37, 35.6 }, .{ 39, 34 } }, 1.8, background);
    }

    // Split the title's ten-unit lettering into convex strips for the scene renderer.
    fn drawLettering(s: *Scene, dy: f32) void {
        const Letter = struct {
            scene: *Scene,
            origin: Vec2,
            color: Color,

            fn point(l: @This(), x: f32, y: f32) Vec2 {
                return l.origin + Vec2{ 1.89 * x - 0.357 * y, 2.1 * y };
            }

            fn strip(
                l: @This(),
                top: f32,
                left: f32,
                right: f32,
                bottom: f32,
                end_left: f32,
                end_right: f32,
            ) void {
                const corners = [_]Vec2{
                    l.point(left, top),
                    l.point(right, top),
                    l.point(end_right, bottom),
                    l.point(end_left, bottom),
                };
                l.scene.polygon(&corners, l.color);
            }
        };
        const lefts = [_]f32{ 0, 90, 125, 206, 241, 265, 336, 407, 492, 563 };
        for ("MINI FEVER", lefts) |ch, x| {
            const color = if (dy != 0) casing else if (x < 265) white else coral;
            const l = Letter{ .scene = s, .origin = .{ 60 + x * 0.21, 17 + dy }, .color = color };
            switch (ch) {
                'M' => {
                    l.strip(0, 0, 2.6, 10, 0, 2.6);
                    l.strip(0, 6.4, 9, 10, 6.4, 9);
                    l.strip(0, 0.25, 2.7, 4, 2.25, 4.5);
                    l.strip(0, 6.3, 8.75, 4, 4.5, 6.75);
                    l.strip(4, 2.25, 6.75, 8.5, 4.5, 4.5);
                },
                'I' => l.strip(0, 0, 2.8, 10, 0, 2.8),
                'N' => {
                    l.strip(0, 0, 2.6, 10, 0, 2.6);
                    l.strip(0, 5.4, 8, 10, 5.4, 8);
                    l.strip(0, 0, 2.6, 10, 5.4, 8);
                },
                'F', 'E' => {
                    l.strip(0, 0, 2.8, 10, 0, 2.8);
                    l.strip(0, 0, 7, 2.3, 0, 7);
                    l.strip(3.9, 0, 6.2, 6.1, 0, 6.2);
                    if (ch == 'E') l.strip(7.7, 0, 7, 10, 0, 7);
                },
                'V' => {
                    l.strip(0, 0, 3, 10, 2.6, 5);
                    l.strip(0, 5.6, 8.6, 10, 3.6, 6);
                },
                'R' => {
                    l.strip(0, 0, 2.8, 10, 0, 2.8);
                    l.strip(0, 0, 6.6, 2.2, 0, 8);
                    l.strip(1.4, 5.2, 8, 5, 5.2, 8);
                    l.strip(4.3, 0, 8, 6.5, 0, 6.4);
                    l.strip(6.4, 3.5, 6.4, 10, 5.2, 8.4);
                },
                else => {},
            }
        }
    }

    /// Header: brand, budget, cargo legend, service clock, and the score.
    fn drawHeader(s: *Scene, w: *const sim.World, ui: Ui) void {
        const width = board_size[0];
        s.box(.{ width / 2, top_bar / 2 }, .{ 1, 0 }, width / 2 + 40, top_bar / 2, panel);
        s.box(.{ width / 2, top_bar }, .{ 1, 0 }, width / 2 + 40, 0.6, rule);
        s.drawBrand();
        s.drawBudget(w.balance);
        s.drawCargoLegend(w);
        s.drawClock(w.elapsed, ui.paused);
        s.drawScore(w);
    }

    // Lowercase letters need a taller cap line than our all-caps signs at small sizes.
    fn caption(s: *const Scene) TextStyle {
        return .{
            .size = if (s.lettering != null) 9 else 7,
            .color = muted,
            .tracking = 1.4,
            .@"align" = .right,
        };
    }

    fn drawCaption(s: *Scene, label: []const u8, right: f32) void {
        const style = s.caption();
        s.text(label, right, 18 - style.size, style);
    }

    fn drawBudget(s: *Scene, balance: u64) void {
        var buffer: [figure_len_max]u8 = undefined;
        const figure = print(&buffer, "{d}", .{balance});
        // A long balance shrinks to stay within 100 units, clear of the cargo legend.
        const unit = s.textWidth(figure, .{ .size = 1, .bold = true, .tracking = 1 });
        const figure_size = @min(19, 100 / unit);
        s.drawCaption("Budget", 310);
        s.text(figure, 310, 24, .{
            .size = figure_size,
            .bold = true,
            .color = mint,
            .tracking = 1,
            .@"align" = .right,
        });
    }

    /// What the lines carry, ending with the goods delivered to cities so far.
    fn drawCargoLegend(s: *Scene, w: *const sim.World) void {
        var goods_total: u32 = 0;
        for (w.stations[0..w.station_count]) |st| goods_total += st.goods_received;
        var buffer: [message_len_max]u8 = undefined;
        const goods = print(&buffer, "Goods in cities  {d}", .{goods_total});
        const loads = [_]Economy.Load{ .miner, .ore, .goods };
        const titles = [_][]const u8{ "Worker", "Ore", goods };
        const lefts = if (s.lettering != null)
            [_]f32{ 367, 459, 530 }
        else
            [_]f32{ 395, 501, 580 };
        for (loads, titles, lefts) |load, title, x| {
            s.loadIcon(load, .{ x, 28 });
            const color = if (load == .goods) mint else white;
            s.text(title, x + 14, 23, .{ .size = 10, .color = color, .bold = true });
        }
    }

    /// The service clock opens at 17:42 and runs 1.8 minutes a second; its dot turns amber
    /// while paused.
    fn drawClock(s: *Scene, elapsed: f64, paused: bool) void {
        const minutes = clockMinutes(elapsed);
        var buffer: ["00:00".len]u8 = undefined;
        const clock = print(&buffer, "{d:0>2}:{d:0>2}", .{ minutes / 60, minutes % 60 });
        const x: f32 = if (s.lettering != null) 826 else 914;
        s.disc(.{ x - 12, 28 }, 4.5, if (paused) amber else mint);
        const clock_style: TextStyle = .{ .size = 12, .bold = true, .tracking = 0.8 };
        s.text(clock, x, 22, clock_style);
        if (paused) {
            const native = s.lettering != null;
            const paused_x = if (native) x - 28 else x + s.textWidth(clock, clock_style) + 12;
            const paused_style: TextStyle = .{
                .size = 10,
                .color = amber,
                .bold = true,
                .tracking = 1.2,
                .@"align" = if (native) .right else .left,
            };
            s.text("Paused", paused_x, 23, paused_style);
        }
    }

    /// Town levels reached and riders who gave up waiting.
    fn drawScore(s: *Scene, w: *const sim.World) void {
        const tally: TextStyle = .{ .size = 19, .bold = true, .tracking = 1, .@"align" = .right };

        var levels_buffer: [figure_len_max]u8 = undefined;
        const levels_total = Light.totalLevels(w.stations[0..w.station_count]);
        const levels = print(&levels_buffer, "{d}", .{levels_total});
        var levels_style = tally;
        levels_style.color = amber;
        s.drawCaption("Town levels", 1130);
        s.text(levels, 1130, 24, levels_style);

        var missed_buffer: [figure_len_max]u8 = undefined;
        const missed = print(&missed_buffer, "{d}", .{w.missed});
        var missed_style = tally;
        missed_style.color = if (w.missed > 0) amber else muted;
        if (s.lettering != null) {
            missed_style.size *= @min(1, 100 / s.textWidth(missed, tally));
        }
        s.drawCaption("Gave up", 1250);
        s.text(missed, 1250, 24, missed_style);
    }

    /// Footer: the selected line, its train slots, what it is doing, and the controls.
    fn drawFooter(s: *Scene, w: *const sim.World, ui: Ui) void {
        const width = board_size[0];
        const height = board_size[1];
        const top = height - bottom_bar;
        const half_height = bottom_bar / 2;
        s.box(.{ width / 2, height - half_height }, .{ 1, 0 }, width / 2 + 40, half_height, panel);
        s.box(.{ width / 2, top }, .{ 1, 0 }, width / 2 + 40, 0.6, rule);
        const middle = top + bottom_bar / 2;
        s.drawLineBadge(w, middle);
        s.drawTrainSlots(&w.services[w.selected], line_colors[w.selected], middle);
        s.drawLineStatus(w, ui, middle);
        s.drawControls(middle, ui.touch_hints);
    }

    /// The selected line's tag and name, dimmed until it has track.
    fn drawLineBadge(s: *Scene, w: *const sim.World, middle: f32) void {
        const built = w.services[w.selected].line != null;
        const badge_color = if (built) line_colors[w.selected] else border;
        s.roundRect(.{ 42, middle }, .{ 1, 0 }, 17, 11, 5, badge_color);
        s.text(network.labels[w.selected], 42, middle - 5.5, .{
            .size = 11,
            .bold = true,
            .color = if (built) background else muted,
            .@"align" = .center,
        });
        s.text(line_names[w.selected], 72, middle - 5.5, .{
            .size = 11,
            .bold = true,
            .color = if (built) white else muted,
            .tracking = 0.8,
        });
    }

    /// Parked trains still occupy a slot, even though they add nothing to the running cost.
    fn drawTrainSlots(s: *Scene, service: *const sim.Service, color: Color, middle: f32) void {
        for (0..sim.max_trains) |slot| {
            const center = Vec2{ 163 + @as(f32, @floatFromInt(slot)) * 22, middle };
            const used = slot < service.train_count;
            s.roundRect(center, .{ 1, 0 }, 9, 5.5, 2.5, if (used) white else border);
            s.roundRect(center, .{ 1, 0 }, 7.5, 4, 1.5, if (used) color else panel);
        }
    }

    /// What the selected line is doing; a line with trains shows their running cost underneath.
    fn drawLineStatus(s: *Scene, w: *const sim.World, ui: Ui, middle: f32) void {
        var status_buffer: [status_len_max]u8 = undefined;
        const status = lineStatus(w, ui, &status_buffer);
        const running = w.services[w.selected].runningCount();
        const show_cost = running > 0 and ui.drag_from == null and ui.rejected_cost == null;
        const status_top = if (show_cost) middle - s.caption().size - 3 else middle - 4.5;
        const status_style: TextStyle = .{ .size = 9, .color = status.color, .tracking = 1.1 };
        s.text(status.text, 232, status_top, status_style);
        if (show_cost) {
            var cost_buffer: [message_len_max]u8 = undefined;
            const cost = running * operating.per_minute;
            const cost_status = print(&cost_buffer, "Trains cost {d} a minute", .{cost});
            s.text(cost_status, 232, middle + 4, .{
                .size = s.caption().size,
                .color = muted,
                .tracking = 1,
            });
        }
    }

    fn drawControls(s: *Scene, middle: f32, touch: bool) void {
        const right = board_size[0] - 28;
        var hint = s.caption();
        hint.tracking = 1;
        if (touch) {
            s.text("Drag empty land to pan * Tap Pan to drag anywhere", right, middle - 10, hint);
            s.text("Tap Move end then drag an end to replace it", right, middle + 3, hint);
            return;
        }
        var buffer: [message_len_max]u8 = undefined;
        const controls = print(
            &buffer,
            "Tab line * 0 fit map * T add train {d} * Space pause * R restart",
            .{sim.train_price},
        );
        s.text(controls, right, middle - hint.size - 3, hint);
        s.text(
            "Shift-T retires train * Shift-drag moves end * Right-click removes line",
            right,
            middle + 3,
            hint,
        );
    }

    /// The message on the footer for the selected line, colored by whether the player can go ahead.
    fn lineStatus(w: *const sim.World, ui: Ui, buffer: []u8) Status {
        if (ui.drag_from) |from| {
            if (ui.move_end) return moveEndStatus(w, ui, from, buffer);
            return dragStatus(w, ui, from, buffer);
        }
        if (ui.rejected_cost) |cost| {
            const message = print(buffer, "Not enough funds * Cost {d}", .{cost});
            return .{ .text = message, .color = amber };
        }
        const service = &w.services[w.selected];
        if (service.line) |*line| {
            return trainStatus(service, line, network.labels[w.selected], buffer);
        }
        return .{ .text = openingHint(w), .color = muted };
    }

    /// What releasing a moved end of the selected line would do.
    fn moveEndStatus(w: *const sim.World, ui: Ui, from: usize, buffer: []u8) Status {
        assert(ui.move_end);
        if (ui.hover) |hover| {
            if (endpoint.cost(w, &w.services[w.selected], from, hover)) |cost| {
                if (cost > w.balance) {
                    const message = print(buffer, "New track costs {d} * Need {d} more", .{
                        cost,
                        cost - w.balance,
                    });
                    return .{ .text = message, .color = amber };
                }
                const message = print(buffer, "Release on {s} * {s} ends there for {d}", .{
                    stationName(hover),
                    network.labels[w.selected],
                    cost,
                });
                return .{ .text = message, .color = mint };
            }
        }
        const replaced = stationName(from);
        const message = print(buffer, "Drag to the station that replaces {s}", .{replaced});
        return .{ .text = message, .color = white };
    }

    /// What releasing a drag that opens or extends the selected line would do.
    fn dragStatus(w: *const sim.World, ui: Ui, from: usize, buffer: []u8) Status {
        assert(!ui.move_end);
        const tag = network.labels[w.selected];
        const built = w.services[w.selected].line != null;
        if (ui.hover) |hover| {
            if (w.canConnect(from, hover)) {
                const cost = w.connectionCost(from, hover);
                const purchase = if (built) "Track" else "Track + train";
                if (cost > w.balance) {
                    const message = print(buffer, "{s} costs {d} * Need {d} more", .{
                        purchase,
                        cost,
                        cost - w.balance,
                    });
                    return .{ .text = message, .color = amber };
                }
                const message = print(buffer, "Release on {s} * {s} costs {d}", .{
                    stationName(hover),
                    purchase,
                    cost,
                });
                return .{ .text = message, .color = mint };
            }
        }
        if (!built) return .{ .text = openingHint(w), .color = white };
        if (!canStartAt(w, from)) {
            const message = print(buffer, "Extend {s} from a station at either end", .{tag});
            return .{ .text = message, .color = white };
        }
        const other = network.labels[1 - w.selected];
        const message = print(buffer, "Drag to a station off {s} and {s} to extend {s}", .{
            tag,
            other,
            tag,
        });
        return .{ .text = message, .color = white };
    }

    /// How to open the selected line. A line opened beside another has to share one station
    /// with it.
    fn openingHint(w: *const sim.World) []const u8 {
        if (w.services[1 - w.selected].line == null) {
            return "Drag between two stations to open the line";
        }
        if (w.selected == 0) return "Open T1 between a T2 station and one off T2";
        return "Open T2 between a T1 station and one off T1";
    }

    /// The longest train status: every train named in full, then the count waiting for funds.
    const train_status_len_max = sim.max_trains * std.fmt.count(" * {s} {s} {d}/{d}", .{
        "Boarding at",
        station_name_longest,
        sim.train_capacity,
        sim.train_capacity,
    }) + " aboard".len + std.fmt.count(" * {d} waiting for funds * Need {d} each", .{
        sim.max_trains,
        operating.per_minute,
    });

    /// One part per train, such as "To Millbank 3/6 * At Highmoor 2/6". Trains waiting for
    /// their running cost are counted together at the end.
    fn trainStatus(
        service: *const sim.Service,
        line: *const sim.Line,
        tag: []const u8,
        buffer: []u8,
    ) Status {
        if (service.train_count == 0) {
            const message = print(buffer, "No trains on {s} * T adds one for {d}", .{
                tag,
                sim.train_price,
            });
            return .{ .text = message, .color = muted };
        }
        assert(buffer.len >= train_status_len_max);
        var out: std.Io.Writer = .fixed(buffer);
        var unpaid: usize = 0;
        for (service.trainSlice()) |t| {
            if (t.cost.parked()) {
                unpaid += 1;
                continue;
            }
            const verb = if (t.moving)
                "To"
            else if (service.train_count == 1)
                "Boarding at"
            else
                "At";
            const separator = if (out.end > 0) " * " else "";
            out.print("{s}{s} {s} {d}/{d}", .{
                separator,
                verb,
                stationName(line.stops[t.stop]),
                t.riders.len,
                sim.train_capacity,
            }) catch unreachable;
        }
        if (unpaid == 0) {
            if (service.train_count == 1) out.writeAll(" aboard") catch unreachable;
            return .{ .text = out.buffered(), .color = white };
        }
        const separator = if (out.end > 0) " * " else "";
        out.print("{s}{d} waiting for funds * Need {d} each", .{
            separator,
            unpaid,
            operating.per_minute,
        }) catch unreachable;
        return .{ .text = out.buffered(), .color = amber };
    }

    const status_len_max = @max(message_len_max, train_status_len_max);
};
