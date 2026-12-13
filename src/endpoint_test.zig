const std = @import("std");
const Economy = @import("Economy.zig");
const sim = @import("sim.zig");
const endpoint = @import("endpoint.zig");
const network = @import("network.zig");
const expect = std.testing.expect;
const equal = std.testing.expectEqual;

fn equalShapes(expected: []const sim.Shape, actual: []const sim.Shape) !void {
    try std.testing.expectEqualSlices(sim.Shape, expected, actual);
}

fn setup(w: *sim.World) void {
    w.init(1);
    for (w.stationSlice()) |*s| s.spawn_timer = std.math.inf(f32);
    w.stations[0].pos = .{ 0, 0 };
    w.stations[1].pos = .{ 404, 0 };
    w.stations[2].pos = .{ 804, 0 };
    w.stations[5].pos = .{ 404, 704 };
}

test "a move buys only the replacement leg and ordinary dragging still extends" {
    var w: sim.World = undefined;
    setup(&w);
    const s = &w.services[0];
    try expect(!endpoint.move(&w, s, 0, 1));
    try expect(w.connect(0, 1));
    try expect(w.connect(1, 2));
    try equal(1, endpoint.anchor(s, 2));
    try equal(704, endpoint.cost(&w, s, 2, 5));
    w.balance = 704;
    try expect(endpoint.move(&w, s, 2, 5));
    try equal(0, w.balance);
    try equal(-704, w.stations[5].transactions[0].amount);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 5 }, s.line.?.stopSlice());
    try equal(1108, s.line.?.route.totalLength());
    try equal(1, s.train_count);
    w.balance = 804;
    try expect(w.connect(2, 0));
    try std.testing.expectEqualSlices(usize, &.{ 2, 0, 1, 5 }, s.line.?.stopSlice());
}

test "invalid and unaffordable edits leave service, money and riders untouched" {
    var w: sim.World = undefined;
    setup(&w);
    const s = &w.services[0];
    try expect(w.connect(0, 1));
    try expect(w.connect(1, 2));
    w.stations[0].waiting.push(.square);
    s.trains[0].riders.push(.circle);
    w.balance = 703;
    try expect(!endpoint.move(&w, s, 1, 5));
    try expect(!endpoint.move(&w, s, 0, 2));
    try expect(!endpoint.move(&w, s, 2, 2));
    try expect(!endpoint.move(&w, s, 0, 5));
    try equal(703, w.balance);
    try equal(0, w.missed);
    try equal(1, w.stations[0].waiting.len);
    try equal(1, s.trains[0].riders.len);
    try equal(0, w.stations[5].transactions[0].amount);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, s.line.?.stopSlice());
    try equal(sim.Vec2{ 52, 0 }, w.trainPose(0).?.pos);
}

test "a stopped train moves platforms without touching queues, riders or cargo" {
    var w: sim.World = undefined;
    setup(&w);
    const s = &w.services[0];
    const t = &s.trains[0];
    try expect(w.connect(0, 1));
    try expect(w.connect(1, 2));
    w.balance = 704;
    w.stations[0].waiting.push(.square);
    w.stations[1].waiting.push(.circle);
    w.stations[1].waiting.push(.triangle);
    t.riders.push(.square);
    t.riders.push(.circle);
    t.riders.push(.triangle);
    t.wagon.insert(.goods);
    try expect(endpoint.move(&w, s, 0, 5));
    try equal(0, w.missed);
    try equal(0, w.delivered);
    try equalShapes(&.{.square}, w.stations[0].waiting.slice());
    try equalShapes(&.{ .circle, .triangle }, w.stations[1].waiting.slice());
    try equalShapes(&.{ .square, .circle, .triangle }, t.riders.slice());
    try expect(t.wagon.contains(.goods));
    try equal(sim.Vec2{ 404, 652 }, w.trainPose(0).?.pos);
}

test "both directions keep progress on a moving two-stop line" {
    var w: sim.World = undefined;
    setup(&w);
    const s = &w.services[0];
    try expect(w.connect(0, 1));
    try expect(w.addTrain());
    w.update(0.81);
    // 300 units between platforms takes 2.6 seconds. Replace it halfway.
    w.update(1.3);
    w.balance = 704;
    try expect(endpoint.move(&w, s, 0, 5));
    for (w.trainSlice()) |t| {
        try expect(t.moving);
        try std.testing.expectApproxEqAbs(352, t.dist, 0.001);
        try std.testing.expectApproxEqAbs(2.3, t.timer, 0.001);
    }
    w.update(0.1);
    try expect(s.trains[0].dist > 352 and s.trains[1].dist < 352);
    w.update(2.3);
    try equal(sim.Vec2{ 404, 52 }, w.trainPose(0).?.pos);
    try equal(sim.Vec2{ 404, 652 }, w.trainPose(1).?.pos);
}

test "moving the first stop leaves trains on retained track in place" {
    var w: sim.World = undefined;
    setup(&w);
    try expect(w.connect(1, 2));
    w.update(0.81);
    w.update(1);
    try expect(w.connect(1, 0));
    var control = w;
    w.balance = 704;
    try expect(endpoint.move(&w, &w.services[0], 0, 5));
    for (0..60) |_| {
        try expect(sim.length(w.trainPose(0).?.pos - control.trainPose(0).?.pos) < 0.001);
        w.update(1.0 / 60.0);
        control.update(1.0 / 60.0);
    }
}

test "an end can move along the other line, taking the interchange with it" {
    var w: sim.World = undefined;
    setup(&w);
    try expect(w.connect(0, 1));
    const first = &w.services[0];
    w.selected = 1;
    // An empty selected service adds no train to the price of the other line's track.
    try equal(704, endpoint.cost(&w, first, 0, 5));
    w.balance = 4000;
    try expect(w.connect(1, 2));
    try expect(w.connect(1, 5));
    const pose = w.trainPose(0).?;
    // Station 0 for 5 would add a second shared stop. Station 1 for 5 moves the only one.
    try equal(null, endpoint.cost(&w, first, 0, 5));
    try equal(null, endpoint.cost(&w, first, 1, 7));
    try expect(endpoint.move(&w, first, 1, 5));
    try std.testing.expectEqualSlices(usize, &.{ 0, 5 }, first.line.?.stopSlice());
    try std.testing.expectEqualSlices(usize, &.{ 5, 1, 2 }, w.services[1].line.?.stopSlice());
    try equal(5, network.interchange(&w));
    try equal(pose.pos, w.trainPose(0).?.pos);
}

fn run(w: *sim.World, seconds: usize) void {
    for (0..seconds * 60) |_| w.update(1.0 / 60.0);
}

// Two miners stranded on the first line used to reserve half the mine's capacity forever.
test "moving the mine end frees its full capacity for another line" {
    var w: sim.World = undefined;
    w.init(42);
    w.addBudget();
    w.addBudget();
    const s = &w.services[0];
    try expect(w.connect(0, 3));
    try expect(w.addTrain());
    try expect(w.addTrain());
    run(&w, 1);
    var carried: usize = 0;
    for (s.trainSlice()) |t| carried += @intFromBool(t.wagon.contains(.miner));
    try equal(2, carried);
    try expect(endpoint.move(&w, s, 3, 2));
    for (s.trainSlice()) |t| try expect(!t.wagon.contains(.miner));
    w.selected = 1;
    try expect(w.connect(0, 3));
    run(&w, 60);
    try equal(Economy.capacity, w.industry.miners + w.industry.ore);
}

// Each move takes away one kind of workplace. Loads a stop of the new line still takes stay on
// board, so a move never throws away a delivery the line can still make.
test "a move keeps loads the line still takes and drops only the rest" {
    var w: sim.World = undefined;
    setup(&w);
    w.balance = 100000;
    const s = &w.services[0];
    const t = &s.trains[0];
    try expect(w.connect(3, 1));
    try expect(w.connect(1, 4));
    for (std.enums.values(Economy.Load)) |load| t.wagon.insert(load);
    // The mine end goes to a town: only the miner has nowhere to get off.
    try expect(endpoint.move(&w, s, 3, 2));
    try expect(!t.wagon.contains(.miner));
    try expect(t.wagon.contains(.maker));
    try expect(t.wagon.contains(.ore));
    try expect(t.wagon.contains(.goods));
    // The factory end goes to a town too, so the maker and ore go. Goods have three towns.
    try expect(endpoint.move(&w, s, 4, 5));
    try equal(1, t.wagon.count());
    try expect(t.wagon.contains(.goods));
    try std.testing.expectEqualSlices(usize, &.{ 2, 1, 5 }, s.line.?.stopSlice());
    // Freight never counts as missed riders.
    try equal(0, w.missed);

    // Goods lose their last town when it becomes the mine. Ore still has the factory.
    var other: sim.World = undefined;
    setup(&other);
    other.balance = 100000;
    try expect(other.connect(0, 4));
    other.services[0].trains[0].wagon.insert(.goods);
    other.services[0].trains[0].wagon.insert(.ore);
    try expect(endpoint.move(&other, &other.services[0], 0, 3));
    try equal(1, other.services[0].trains[0].wagon.count());
    try expect(other.services[0].trains[0].wagon.contains(.ore));
}

// A hold waits for output this stop ships to a stop ahead. It stays while a stop ahead still
// takes that output, and ends when none does or the train now stands at another station.
test "a move keeps a freight hold only while its stop and destination remain" {
    var w: sim.World = undefined;
    setup(&w);
    w.balance = 100000;
    const s = &w.services[0];
    const t = &s.trains[0];
    try expect(w.connect(0, 3));
    try expect(w.connect(3, 4));
    // The train stands at the mine on its way to the factory, holding for ore.
    t.stop = 1;
    t.dir = 1;
    t.dist = s.line.?.platform(1, 1);
    t.from = t.dist;
    t.holding_for = .ore;
    try expect(endpoint.move(&w, s, 0, 1));
    try equal(.ore, t.holding_for);
    try equal(3, s.line.?.stops[t.stop]);
    // A town replaces the factory ahead, so the ore has nowhere to go.
    try expect(endpoint.move(&w, s, 4, 5));
    try equal(null, t.holding_for);

    // A train at the moved end stands at another station, even with the factory still ahead.
    var other: sim.World = undefined;
    setup(&other);
    other.balance = 100000;
    try expect(other.connect(3, 4));
    const held = &other.services[0].trains[0];
    try equal(0, held.stop);
    held.holding_for = .ore;
    try expect(endpoint.move(&other, &other.services[0], 3, 0));
    try equal(null, held.holding_for);
    try std.testing.expectEqualSlices(usize, &.{ 0, 4 }, other.services[0].line.?.stopSlice());
}

// Only an edit that cuts a town off drops the transfers bound for it at a workplace, keeping the
// rest in order. Towns keep their riders until a new one needs the place, as before.
test "moving an end drops only cut-off transfers at the factory, once and in order" {
    var w: sim.World = undefined;
    setup(&w);
    w.balance = 100000;
    w.stations[4].pos = .{ 404, 404 };
    try expect(w.connect(0, 4));
    w.selected = 1;
    try expect(w.connect(4, 1));
    try expect(w.connect(1, 2));
    const factory = &w.stations[4].waiting;
    const queue = [_]sim.Shape{ .triangle, .circle, .triangle, .circle, .square };
    for (queue) |dest| factory.push(dest);
    w.stations[0].waiting.push(.triangle);
    const s = &w.services[1];
    // Station 6 is another triangle town, so every transfer can still get there.
    try expect(endpoint.move(&w, s, 2, 6));
    try equal(0, w.missed);
    try equalShapes(&queue, factory.slice());
    // Station 5 is a square town, so the triangles give up.
    try expect(endpoint.move(&w, s, 6, 5));
    try equal(2, w.missed);
    try equalShapes(&.{ .circle, .circle, .square }, factory.slice());
    try equalShapes(&.{.triangle}, w.stations[0].waiting.slice());
    w.selected = 0;
    w.disconnect();
    try equal(4, w.missed);
    try equalShapes(&.{.square}, factory.slice());
}
