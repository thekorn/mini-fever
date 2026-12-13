//! Rill Sound and its catchment, in world coordinates shared by placement and drawing.
const std = @import("std");
const sim = @import("sim.zig");
const Vec2 = sim.Vec2;
const Route = sim.Route;

pub const Terrain = struct {
    shore: Route = .{},
    sea_edge: f32,
    rivers: [3]Route = @splat(.{}),
    hills: [9]Vec2 = undefined,
    islands: [7]Vec2 = undefined,
    sound: Vec2 = undefined,

    pub fn generate(random: std.Random) Terrain {
        const north = random.boolean();
        const bottom = sim.world_min[1] + sim.world_size[1];
        var t: Terrain = .{ .sea_edge = if (north) sim.world_min[1] else bottom };
        const inland: f32 = if (north) 1 else -1;
        // Twelve spans of 320 keep the shore monotone in x, even at the deepest inlet.
        var depth = range(random, 350, 850);
        var previous: Vec2 = .{ sim.world_min[0], t.sea_edge + inland * depth };
        for (1..13) |i| {
            depth = std.math.clamp(depth + range(random, -300, 300), 300, 930);
            const mouth: Vec2 = .{ previous[0] + 320, t.sea_edge + inland * depth };
            appendLeg(&t.shore, previous, mouth);
            previous = mouth;
            if (i % 4 != 2) continue;
            const river = &t.rivers[i / 4];
            var p = mouth;
            for (1..6) |step| {
                const y = mouth[1] + inland * (sim.world_size[1] - depth) * @as(f32, @floatFromInt(step)) / 5;
                // Keep a straight stretch between bends so adjacent legs never double back.
                const x = std.math.clamp(p[0] + range(random, -220, 220), mouth[0] - 450, mouth[0] + 450);
                const next: Vec2 = .{ x, y };
                appendLeg(river, p, next);
                p = next;
            }
        }
        t.sound = .{ range(random, -750, 2050), t.sea_edge + inland * 165 };
        for (&t.islands, 0..) |*island, i| {
            const x = sim.world_min[0] + @as(f32, @floatFromInt(i)) * 540 + range(random, 130, 420);
            const y = range(random, 100, @abs(t.shoreY(x) - t.sea_edge) - 120);
            island.* = .{ x, t.sea_edge + inland * y };
            if (@abs(x - t.sound[0]) < 480) island.*[1] = t.sea_edge + inland * 80;
        }
        for (&t.hills) |*hill| {
            while (true) {
                const p = point(random, .{ -1120, -600 }, .{ 2400, 1320 });
                if (!t.onLand(p, 160)) continue;
                hill.* = p;
                break;
            }
        }
        return t;
    }

    fn appendLeg(path: *Route, a: Vec2, b: Vec2) void {
        const leg = Route.octilinear(a, b);
        const points = leg.slice()[@intFromBool(path.len != 0)..];
        @memcpy(path.points[path.len..][0..points.len], points);
        path.len += points.len;
    }

    fn shoreY(t: *const Terrain, x: f32) f32 {
        const points = t.shore.slice();
        for (points[0 .. points.len - 1], points[1..]) |a, b| {
            if (x <= b[0]) return a[1] + (b[1] - a[1]) * (x - a[0]) / (b[0] - a[0]);
        }
        unreachable;
    }

    pub fn onLand(t: *const Terrain, p: Vec2, margin: f32) bool {
        const y = t.shoreY(p[0]);
        if ((p[1] - y) * (t.sea_edge - y) >= 0 or t.shore.distanceTo(p) < margin) return false;
        for (&t.rivers) |*river| if (river.distanceTo(p) < margin + 12) return false;
        return true;
    }
};

fn range(random: std.Random, lo: f32, hi: f32) f32 {
    return lo + random.float(f32) * (hi - lo);
}

pub fn point(random: std.Random, lo: Vec2, hi: Vec2) Vec2 {
    return .{ range(random, lo[0], hi[0]), range(random, lo[1], hi[1]) };
}
