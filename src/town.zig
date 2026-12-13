//! Low town blocks around each station, laid out once per world from its seed. Keeping blocks
//! clear of every corridor a line could take tests each candidate against a route per station
//! pair, far too much work to repeat every frame for a layout that never changes.
const std = @import("std");
const assert = std.debug.assert;
const sim = @import("sim.zig");
const Vec2 = sim.Vec2;
const splat = sim.splat;

/// Blocks sit on a square grid around their station, trimmed to a disc.
const grid_radius = 5;
const grid_side = 2 * grid_radius + 1;
const disc_radius = 5.2;
const blocks_per_station_max = grid_side * grid_side;
const blocks_max = sim.max_stations * blocks_per_station_max;

comptime {
    assert(disc_radius < grid_radius * std.math.sqrt2);
    assert(blocks_max <= std.math.maxInt(u16));
}

pub const Block = struct {
    pos: Vec2,
    size: Vec2,
    /// Picks the darker of the two block shades.
    dark: bool,
};

pub const Town = struct {
    blocks: [blocks_max]Block = undefined,
    /// One past each station's last block; a station's blocks start where the previous end.
    ends: [sim.max_stations]u16 = @splat(0),
    station_count: u8 = 0,

    /// Lays out every station's blocks, keeping the station, its labels and corridors clear.
    pub fn layout(town: *Town, seed: u64, stations: []const sim.Station) void {
        assert(stations.len > 0);
        assert(stations.len <= sim.max_stations);
        var rng = std.Random.DefaultPrng.init(seed);
        const random = rng.random();
        var count: u16 = 0;
        for (stations, 0..) |station, station_index| {
            const dir = direction(station_index);
            const across = Vec2{ -dir[1], dir[0] };
            for (0..grid_side) |column| {
                const gx = @as(f32, @floatFromInt(column)) - grid_radius;
                for (0..grid_side) |row| {
                    const gy = @as(f32, @floatFromInt(row)) - grid_radius;
                    // Draw every cell's numbers, kept or not, so a seed keeps its exact town.
                    const keep = random.float(f32) > 0.4;
                    const size = Vec2{ 9 + random.float(f32) * 6, 6 + random.float(f32) * 5 };
                    const dark = random.float(f32) > 0.7;
                    if (!keep) continue;
                    if (@sqrt(gx * gx + gy * gy) > disc_radius) continue;
                    const p = station.pos + dir * splat(gx * 19) + across * splat(gy * 16);
                    if (!clear(stations, station.pos, p)) continue;
                    town.blocks[count] = .{ .pos = p, .size = size, .dark = dark };
                    count += 1;
                }
            }
            assert(count <= (station_index + 1) * blocks_per_station_max);
            town.ends[station_index] = count;
        }
        town.station_count = @intCast(stations.len);
    }

    pub fn stationBlocks(town: *const Town, station_index: usize) []const Block {
        assert(station_index < town.station_count);
        const start = if (station_index == 0) 0 else town.ends[station_index - 1];
        return town.blocks[start..town.ends[station_index]];
    }
};

/// Odd stations lay their grid on the diagonal, so neighboring towns do not look stamped.
pub fn direction(station_index: usize) Vec2 {
    if (station_index % 2 == 1) return .{ std.math.sqrt1_2, std.math.sqrt1_2 };
    return .{ 1, 0 };
}

/// Whether a block at `p` leaves the station, its name below, its platform board above, and
/// every corridor a line could take legible.
fn clear(stations: []const sim.Station, center: Vec2, p: Vec2) bool {
    const d = p - center;
    if (sim.length(d) < 40) return false;
    if (@abs(d[0]) < 90 and d[1] > 0 and d[1] < 50) return false;
    if (@abs(d[0]) < 70 and d[1] < 0 and d[1] > -70) return false;
    for (stations, 0..) |a, i| for (stations[i + 1 ..]) |b| {
        if (sim.Route.octilinear(a.pos, b.pos).distanceTo(p) < 24) return false;
    };
    return true;
}
