//! The same elevation samples determine the water on the board and where stops can fit.
const std = @import("std");
const sim = @import("sim.zig");
const Vec2 = sim.Vec2;

pub const step = 60;
pub const cols = 1 + @as(usize, @intFromFloat(sim.world_size[0] / step));
pub const rows = 1 + @as(usize, @intFromFloat(sim.world_size[1] / step));
const count = cols * rows;
const Heights = [count]f32;

pub fn position(i: usize) Vec2 {
    return sim.world_min + gridCell(i) * sim.splat(step);
}

fn gridCell(i: usize) Vec2 {
    return .{ @floatFromInt(i % cols), @floatFromInt(i / cols) };
}

pub const Terrain = struct {
    water: [count]bool,
    rivers: [7]sim.Route = undefined,
    river_count: usize = 0,
    hills: [12]Vec2 = undefined,
    hill_count: usize = 0,
    sound: ?Vec2 = null,

    pub fn generate(random: std.Random) Terrain {
        var heights: Heights = @splat(0);
        // Vary both the scale of the basins and how much small-scale relief breaks up their banks.
        var scale = range(random, 10, 27);
        const roughness = range(random, 0.38, 0.67);
        var strength: f32 = 1;
        for (0..4) |_| {
            addRelief(&heights, random, scale, strength);
            scale /= 2;
            strength *= roughness;
        }
        // Low rims form islands and peninsulas, high rims trap inland lakes.
        const rim = range(random, -1.35, 1.8);
        const half = sim.world_size / sim.splat(2);
        for (&heights, 0..) |*h, i| {
            const d = (position(i) - sim.world_min) / half - sim.splat(1);
            h.* += rim * @reduce(.Add, d * d * d * d);
        }
        // Pick a flooded fraction instead of a fixed elevation, even on very flat maps.
        var sorted = heights;
        std.mem.sortUnstable(f32, &sorted, {}, std.sort.asc(f32));
        const sea_level = sorted[count / 16 + random.uintLessThan(usize, count * 7 / 16)];
        var t: Terrain = .{ .water = undefined };
        for (&t.water, &heights) |*wet, *h| {
            h.* -= sea_level;
            wet.* = h.* <= 0;
        }
        t.drain(&heights, random);

        // Put contours on high ground, leaving room for the full set of rings.
        const peaks = 3 + random.uintLessThan(usize, t.hills.len - 2);
        for (0..peaks) |_| {
            var best: f32 = 0;
            var summit: ?Vec2 = null;
            candidate: for (0..60) |_| {
                const i = random.uintLessThan(usize, count);
                if (heights[i] <= best) continue;
                const p = position(i);
                const offset_from_center = @abs(p - (sim.world_min + half));
                if (@reduce(.Or, offset_from_center > half - sim.splat(160))) continue;
                for (t.hills[0..t.hill_count]) |hill| {
                    if (sim.length(p - hill) < 330) continue :candidate;
                }
                if (!t.onLand(p, 170)) continue;
                best = heights[i];
                summit = p;
            }
            if (summit) |p| {
                t.hills[t.hill_count] = p;
                t.hill_count += 1;
            }
        }
        // Only name a body of water wide enough to contain the lettering.
        var longest: usize = 13;
        for (1..rows - 1) |y| {
            var run: usize = 0;
            for (0..cols) |x| {
                const i = y * cols + x;
                run = if (t.water[i - cols] and t.water[i] and t.water[i + cols]) run + 1 else 0;
                if (run <= longest) continue;
                longest = run;
                t.sound = position(i - run / 2);
            }
        }
        return t;
    }

    const Node = struct {
        index: usize,
        level: f32,

        fn lower(_: void, a: Node, b: Node) std.math.Order {
            return std.math.order(a.level, b.level);
        }
    };

    // Flood inland from every lake and coast, visiting the lowest spillway first. Each
    // sample drains to its predecessor, so springs can share a valley without looping.
    fn drain(t: *Terrain, heights: *const Heights, random: std.Random) void {
        const springs = random.uintLessThan(usize, t.rivers.len + 1);
        if (springs == 0) return;
        var storage: [count * @sizeOf(Node)]u8 align(@alignOf(Node)) = undefined;
        var buffer = std.heap.FixedBufferAllocator.init(&storage);
        const alloc = buffer.allocator();
        var queue: std.PriorityQueue(Node, void, Node.lower) = .empty;
        queue.ensureTotalCapacityPrecise(alloc, count) catch unreachable;
        var next: [count]usize = @splat(count);
        for (t.water, 0..) |wet, i| {
            if (!wet) continue;
            next[i] = i;
            queue.push(alloc, .{ .index = i, .level = 0 }) catch unreachable;
        }
        while (queue.pop()) |node| {
            const x = node.index % cols;
            const y = node.index / cols;
            for (y -| 1..@min(rows, y + 2)) |ny| {
                for (x -| 1..@min(cols, x + 2)) |nx| {
                    const i = ny * cols + nx;
                    if (next[i] != count) continue;
                    next[i] = node.index;
                    const level = @max(heights[i], node.level + 0.015);
                    queue.push(alloc, .{ .index = i, .level = level }) catch unreachable;
                }
            }
        }
        var channel = t.water;
        for (0..springs * 10) |_| {
            var i = random.uintLessThan(usize, count);
            if (channel[i]) continue;
            var path: sim.Route = .{};
            while (!channel[i] and path.len + 1 < path.points.len) {
                path.points[path.len] = position(i);
                path.len += 1;
                i = next[i];
            }
            if (!channel[i] or path.len < 7) continue;
            path.points[path.len] = position(i);
            path.len += 1;
            for (path.slice()) |p| channel[indexAt(p)] = true;
            t.rivers[t.river_count] = path;
            t.river_count += 1;
            if (t.river_count == springs) break;
        }
    }

    pub fn onLand(t: *const Terrain, p: Vec2, margin: f32) bool {
        // Coastlines join edge midpoints. A wet corner can cover at most half a diagonal.
        const radius = margin + step * std.math.sqrt1_2;
        const lo = indexAt(@max(sim.world_min, p - sim.splat(radius)));
        const hi = indexAt(@min(sim.world_min + sim.world_size, p + sim.splat(radius)));
        for (lo / cols..hi / cols + 1) |y| {
            for (lo % cols..hi % cols + 1) |x| {
                const i = y * cols + x;
                if (t.water[i] and sim.length(position(i) - p) <= radius) return false;
            }
        }
        for (t.rivers[0..t.river_count]) |*river| {
            if (river.distanceTo(p) < margin + 12) return false;
        }
        return true;
    }
};

fn indexAt(p: Vec2) usize {
    const xy = (p - sim.world_min) / sim.splat(step);
    return @as(usize, @intFromFloat(xy[1])) * cols + @as(usize, @intFromFloat(xy[0]));
}

// Add one octave of interpolated noise with a fresh origin so ridges don't line up.
fn addRelief(heights: *Heights, random: std.Random, scale: f32, strength: f32) void {
    var lattice: [rows][cols]f32 = undefined;
    const width: usize = @intFromFloat(@as(f32, cols) / scale + 3);
    const height: usize = @intFromFloat(@as(f32, rows) / scale + 3);
    for (lattice[0..height]) |*row| for (row[0..width]) |*h| {
        h.* = range(random, -strength, strength);
    };
    const offset = point(random, sim.splat(0), sim.splat(1));
    for (heights, 0..) |*h, i| {
        const uv = offset + gridCell(i) / sim.splat(scale);
        const x: usize = @intFromFloat(uv[0]);
        const y: usize = @intFromFloat(uv[1]);
        const f = uv - @floor(uv);
        const blend = f * f * (sim.splat(3) - sim.splat(2) * f);
        const top = std.math.lerp(lattice[y][x], lattice[y][x + 1], blend[0]);
        const bottom = std.math.lerp(lattice[y + 1][x], lattice[y + 1][x + 1], blend[0]);
        h.* += std.math.lerp(top, bottom, blend[1]);
    }
}

fn range(random: std.Random, lo: f32, hi: f32) f32 {
    return lo + random.float(f32) * (hi - lo);
}

pub fn point(random: std.Random, lo: Vec2, hi: Vec2) Vec2 {
    return .{ range(random, lo[0], hi[0]), range(random, lo[1], hi[1]) };
}
