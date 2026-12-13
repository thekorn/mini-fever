//! Replace one terminal without rebuilding the rest of the service.
const std = @import("std");
const assert = std.debug.assert;
const Economy = @import("Economy.zig");
const sim = @import("sim.zig");
const network = @import("network.zig");

/// Station the replacement leg starts at, for both the preview and the price.
pub fn anchor(s: *const sim.Service, from: usize) ?usize {
    const line = &(s.line orelse return null);
    if (from == line.stops[0]) return line.stops[1];
    if (from == line.stops[line.len - 1]) return line.stops[line.len - 2];
    return null;
}

pub fn cost(w: *const sim.World, s: *const sim.Service, from: usize, to: usize) ?u64 {
    const neighbor = anchor(s, from) orelse return null;
    if (to >= w.station_count or s.line.?.has(to)) return null;
    if (!network.keepsInterchange(w, s, from, to)) return null;
    return w.trackCost(neighbor, to);
}

pub fn move(w: *sim.World, s: *sim.Service, from: usize, to: usize) bool {
    const price = cost(w, s, from, to) orelse return false;
    if (price > w.balance) return false;

    const line = &s.line.?;
    const old = line.*;
    const end: usize = if (from == line.stops[0]) 0 else line.len - 1;
    w.spend(to, price);
    line.stops[end] = to;
    line.rebuild(w.stationSlice());

    // Both services count incoming workers and ore when reserving space at workplaces.
    // Release reservations for loads the edited line can no longer deliver.
    const deliverable = acceptedLoads(w, line.stopSlice());
    for (s.trains[0..s.train_count]) |*t| {
        relocate(t, &old, line, end);
        t.wagon.setIntersection(deliverable);
        if (t.holding_for) |load| {
            // A hold needs the same supplier and a destination before the next turnaround.
            if (t.stop == end or !acceptedLoads(w, stopsAhead(line, t)).contains(load)) {
                t.holding_for = null;
            }
        }
    }
    w.dropStrandedTransfers();
    for (s.trainSlice()) |*t| {
        assert(t.wagon.subsetOf(deliverable));
        if (t.holding_for) |load| {
            assert(t.stop != end);
            assert(acceptedLoads(w, stopsAhead(line, t)).contains(load));
        }
    }
    return true;
}

fn acceptedLoads(w: *const sim.World, stops: []const usize) Economy.Wagon {
    var loads: Economy.Wagon = .empty;
    for (stops) |station| {
        const shape = w.stations[station].shape;
        for (std.enums.values(Economy.Load)) |load| {
            if (shape.accepts(load)) loads.insert(load);
        }
    }
    return loads;
}

/// Stops a stopped train calls at before it next turns around.
fn stopsAhead(line: *const sim.Line, t: *const sim.Train) []const usize {
    assert(!t.moving);
    assert(t.stop < line.len);
    if (t.dir > 0) return line.stopSlice()[t.stop + 1 ..];
    return line.stopSlice()[0..t.stop];
}

fn relocate(t: *sim.Train, old: *const sim.Line, line: *const sim.Line, end: usize) void {
    // Only changing the first leg moves the origin of the retained track.
    const shift = if (end == 0) line.stop_dist[1] - old.stop_dist[1] else 0;
    if (!t.moving) {
        t.dist = if (t.stop == end) line.platform(end, -t.dir) else t.dist + shift;
        t.from = t.dist;
        return;
    }

    const leaving = if (t.dir > 0) t.stop - 1 else t.stop + 1;
    if (leaving != end and t.stop != end) {
        t.from += shift;
        t.dist += shift;
        return;
    }

    // Keep the same fraction of the trip, including acceleration and braking.
    const before = old.platform(t.stop, t.dir) - t.from;
    const progress = (t.dist - t.from) / before;
    t.from = if (leaving == end) line.platform(end, -t.dir) else t.from + shift;
    const after = line.platform(t.stop, t.dir) - t.from;
    t.dist = t.from + progress * after;
    const trip_time_before = @abs(before) / sim.train_speed + sim.ramp_time;
    const trip_time_after = @abs(after) / sim.train_speed + sim.ramp_time;
    t.timer *= trip_time_after / trip_time_before;
}
