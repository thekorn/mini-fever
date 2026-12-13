//! Two selectable lines. When both are open, exactly one station serves both.
const std = @import("std");
const sim = @import("sim.zig");
const transfer = @import("transfer.zig");

pub const labels = [sim.max_services][]const u8{ "T1", "T2" };

pub fn serves(w: *const sim.World, service: usize, station: usize) bool {
    const line = &(w.services[service].line orelse return false);
    return line.has(station);
}

pub fn interchange(w: *const sim.World) ?usize {
    const first = &(w.services[0].line orelse return null);
    for (first.stopSlice()) |i| if (serves(w, 1, i)) return i;
    return null;
}

/// Pick the nearest track for a right-click, preferring the selected line at ties.
pub fn lineAt(w: *const sim.World, point: sim.Vec2, radius: f32) ?usize {
    var best: ?usize = null;
    var distance = radius;
    for ([_]usize{ w.selected, 1 - w.selected }) |index| {
        const line = &(w.services[index].line orelse continue);
        const d = line.route.distanceTo(point);
        if (d < distance) {
            best = index;
            distance = d;
        }
    }
    return best;
}

pub fn canConnect(w: *const sim.World, a: usize, b: usize) bool {
    if (a == b) return false;
    const other = 1 - w.selected;
    const line = &(w.services[w.selected].line orelse {
        return w.services[other].line == null or serves(w, other, a) != serves(w, other, b);
    });
    const from_a = line.has(a);
    if (from_a == line.has(b)) return false;
    return line.isEnd(if (from_a) a else b) and !serves(w, other, if (from_a) b else a);
}

pub fn canStartAt(w: *const sim.World, from: usize) bool {
    for (0..w.station_count) |to| if (canConnect(w, from, to)) return true;
    return false;
}

/// In addition to the endpoint editor's own checks, a replacement must
/// preserve the number of shared stops. Moving the interchange is allowed.
pub fn keepsInterchange(w: *const sim.World, from: usize, to: usize) bool {
    const other = 1 - w.selected;
    return serves(w, other, from) == serves(w, other, to);
}

pub fn connectionCost(w: *const sim.World, a: usize, b: usize) u64 {
    const leg = sim.Route.octilinear(w.stations[a].pos, w.stations[b].pos);
    const track: u64 = @intFromFloat(@ceil(leg.totalLength() * sim.track_rate));
    return if (w.services[w.selected].line == null) track + sim.train_price else track;
}

/// Both lines form one connected component. A local rider never requests
/// their own town's shape, even when another town shares it.
pub fn reach(w: *const sim.World, station: usize) std.EnumSet(sim.Shape) {
    if (!serves(w, 0, station) and !serves(w, 1, station)) return .empty;
    var shapes: std.EnumSet(sim.Shape) = .empty;
    for (&w.services) |*service| {
        if (service.line) |*line| shapes.setUnion(transfer.cities(w.stations[0..w.station_count], line));
    }
    shapes.remove(w.stations[station].shape);
    return shapes;
}
