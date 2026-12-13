//! Each train pays for its own minutes in service, starting when it joins the line.
const std = @import("std");
const assert = std.debug.assert;
const sim = @import("sim.zig");

pub const per_minute = 70;

pub const Cost = struct {
    seconds: f64 = 0,
    waiting: bool = false,

    /// Keep billing the trip to the terminus, but not the time parked there.
    pub fn tick(cost: *Cost, dt: f32, balance: *u64) void {
        if (!cost.waiting) cost.seconds += dt;
        while (cost.seconds >= 60 and balance.* >= per_minute) {
            balance.* -= per_minute;
            cost.seconds -= 60;
        }
        if (cost.seconds < 60) cost.waiting = false;
    }

    /// Trains already on their way finish the trip, but a parked train stays parked until it
    /// pays, even when an extension turns its terminal into an intermediate stop.
    pub fn canDepart(cost: *Cost, stop: usize, len: usize) bool {
        assert(stop < len);
        if (cost.waiting) {
            assert(cost.seconds >= 60);
            return false;
        }
        cost.waiting = cost.seconds >= 60 and (stop == 0 or stop == len - 1);
        return !cost.waiting;
    }

    pub fn parked(cost: *const Cost) bool {
        return cost.waiting;
    }
};

/// Retire a train without selling the track. Its riders are lost as on disconnect.
/// Retiring the last train takes the line out of passenger reach until a train is bought,
/// so riders waiting at a workplace to change onto it give up as if it were removed.
pub fn retire(w: *sim.World, s: *sim.Service, index: usize) bool {
    if (index >= s.train_count) return false;
    w.missed += @intCast(s.trains[index].riders.len);
    const trains = s.trains[0..s.train_count];
    std.mem.copyForwards(sim.Train, trains[index .. trains.len - 1], trains[index + 1 ..]);
    s.train_count -= 1;
    if (s.train_count == 0) w.dropStrandedTransfers();
    return true;
}
