const std = @import("std");
const sim = @import("sim.zig");
const Plan = @import("transfer.zig").Plan;
const expect = std.testing.expect;
const expectRiders = std.testing.expectEqualSlices;

fn route(stops: []const usize) sim.Line {
    var line: sim.Line = .{ .len = stops.len };
    @memcpy(line.stops[0..line.len], stops);
    return line;
}

test "only trains approaching the interchange pick up indirect riders" {
    var w: sim.World = undefined;
    w.init(1);
    const first = route(&.{ 0, 3, 1, 4 });
    const second = route(&.{ 1, 2, 7 });
    var t: sim.Train = .{ .stop = 1 };
    const toward = Plan.init(w.stationSlice(), &first, &second, &t, .initOne(.square));
    try expect(toward.board.contains(.square));
    try expect(toward.board.contains(.triangle));
    // Circle is behind us, but reachable directly on the return trip.
    try expect(!toward.board.contains(.circle));
    t.dir = -1;
    const away = Plan.init(w.stationSlice(), &first, &second, &t, .initOne(.circle));
    try expect(!away.board.contains(.triangle));
    t.stop = 3;
    const reverse = Plan.init(w.stationSlice(), &first, &second, &t, .initOne(.square));
    try expect(reverse.board.contains(.triangle));
}

test "a transfer joins the local queue and cannot board the incoming service again" {
    var w: sim.World = undefined;
    w.init(1);
    const here = &w.stations[1];
    here.waiting.push(.circle);
    const first = route(&.{ 0, 1 });
    const second = route(&.{ 1, 2 });
    var t: sim.Train = .{ .stop = 1, .dir = -1 };
    t.riders.push(.triangle);
    t.riders.push(.circle);
    const plan = Plan.init(w.stationSlice(), &first, &second, &t, .initOne(.circle));
    try expect(plan.change(&t, here));
    try expect(!plan.change(&t, here));
    try expectRiders(sim.Shape, &.{.circle}, t.riders.slice());
    try expectRiders(sim.Shape, &.{ .circle, .triangle }, here.waiting.slice());
    try expect(here.waiting.takeAny(plan.board) == .circle);
    try expect(here.waiting.takeAny(plan.board) == null);
    const out = Plan.init(w.stationSlice(), &second, &first, &.{}, .initOne(.triangle));
    try expect(here.waiting.takeAny(out.board) == .triangle);
}

test "a full board cannot lose a transfer or deadlock two full trains" {
    var w: sim.World = undefined;
    w.init(1);
    const here = &w.stations[1];
    const plan: Plan = .{ .board = .initOne(.circle), .change_here = .initOne(.triangle) };
    var t: sim.Train = .{};
    while (!here.waiting.full()) here.waiting.push(.triangle);
    while (!t.riders.full()) t.riders.push(.triangle);
    try expect(!plan.change(&t, here));
    try expect(t.riders.full() and here.waiting.full());
    here.waiting.items[3] = .circle;
    try expect(plan.change(&t, here));
    try expect(t.riders.full() and here.waiting.full());
    try expect(t.riders.slice()[sim.train_capacity - 1] == .circle);
    try expect(!here.waiting.take(.circle));
    try expect(here.waiting.take(.triangle));
    try expect(plan.change(&t, here));
    try expect(here.waiting.full());
    try expect(t.riders.len == sim.train_capacity - 1);
}
