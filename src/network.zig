//! Two selectable lines. When both are open, exactly one station serves both.
//! Track decides what the player can build and edit. Only running trains carry passengers.
const std = @import("std");
const sim = @import("sim.zig");
const transfer = @import("transfer.zig");

pub const labels = [sim.max_services][]const u8{ "T1", "T2" };

/// Whether the service's track stops at `station`, with or without trains.
pub fn serves(w: *const sim.World, service: usize, station: usize) bool {
    const line = &(w.services[service].line orelse return false);
    return line.has(station);
}

/// The service's line while at least one train runs on it, for passenger routing.
/// A fully parked line attracts no new riders or transfers until a train is paid.
pub fn carrier(w: *const sim.World, service: usize) ?*const sim.Line {
    const s = &w.services[service];
    for (s.trainSlice()) |*train| {
        if (train.cost.parked()) continue;
        // Removing a line removes its trains.
        std.debug.assert(s.line != null);
        return &s.line.?;
    }
    return null;
}

/// Whether a running train calls at `station`, so its town sends riders and stays lit.
pub fn boards(w: *const sim.World, station: usize) bool {
    for (0..sim.max_services) |service| {
        const line = carrier(w, service) orelse continue;
        if (line.has(station)) return true;
    }
    return false;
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
    // Callers price and build whatever this accepts, so a missing town must stop here.
    if (a >= w.station_count) return false;
    if (b >= w.station_count) return false;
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

/// Replacing stop `from` of `service` with `to` must preserve the number of stops it
/// shares with the other line. Moving the interchange is allowed.
pub fn keepsInterchange(
    w: *const sim.World,
    service: *const sim.Service,
    from: usize,
    to: usize,
) bool {
    for (&w.services) |*other| {
        if (other == service) continue;
        const line = &(other.line orelse continue);
        if (line.has(from) != line.has(to)) return false;
    }
    return true;
}

/// Running lines form one connected component, since two lines share exactly one station.
/// A line without trains adds nothing. A local rider never requests their own town's
/// shape, even when another town shares it.
pub fn reach(w: *const sim.World, station: usize) std.EnumSet(sim.Shape) {
    if (!boards(w, station)) return .empty;
    var shapes: std.EnumSet(sim.Shape) = .empty;
    const stations = w.stations[0..w.station_count];
    for (0..sim.max_services) |service| {
        const line = carrier(w, service) orelse continue;
        shapes.setUnion(transfer.cities(stations, line));
    }
    shapes.remove(w.stations[station].shape);
    return shapes;
}
