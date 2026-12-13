//! A rider keeps the final destination shape on both legs of a journey.
const std = @import("std");
const sim = @import("sim.zig");
const Shapes = std.EnumSet(sim.Shape);

pub fn cities(stations: []const sim.Station, line: *const sim.Line) Shapes {
    var result: Shapes = .empty;
    for (line.stopSlice()) |i| {
        const shape = stations[i].shape;
        if (shape.city()) result.insert(shape);
    }
    return result;
}

pub const Plan = struct {
    board: Shapes,
    change_here: Shapes = .empty,

    pub fn init(
        stations: []const sim.Station,
        line: *const sim.Line,
        other: ?*const sim.Line,
        train: *const sim.Train,
        ahead: Shapes,
    ) Plan {
        var plan: Plan = .{ .board = ahead };
        const connection = other orelse return plan;
        // Wait for the direct train even if it is going the other way right now.
        const indirect = cities(stations, connection).differenceWith(cities(stations, line));
        for (line.stopSlice(), 0..) |station, i| {
            if (!connection.has(station)) continue;
            if (i == train.stop) {
                plan.change_here = indirect;
            } else if ((i > train.stop) == (train.dir > 0)) {
                plan.board.setUnion(indirect);
            }
            break;
        }
        return plan;
    }

    /// If the board is full, keep riding and try again next visit. When both
    /// queues are full a simultaneous exchange keeps the two trains from locking up.
    pub fn change(plan: Plan, train: *sim.Train, here: *sim.Station) bool {
        if (plan.change_here.count() == 0) return false;
        if (here.waiting.full()) {
            if (!train.riders.full()) return false;
            for (train.riders.slice()) |dest| {
                if (!plan.change_here.contains(dest)) continue;
                const boarding = here.waiting.takeAny(plan.board) orelse return false;
                _ = train.riders.take(dest);
                train.riders.push(boarding);
                here.waiting.push(dest);
                return true;
            }
            return false;
        }
        const dest = train.riders.takeAny(plan.change_here) orelse return false;
        here.waiting.push(dest);
        return true;
    }
};
