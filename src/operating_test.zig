const std = @import("std");
const operating = @import("operating.zig");
const sim = @import("sim.zig");

test "trains pay separately for each full minute and keep the remainder" {
    var first: operating.Cost = .{};
    var second: operating.Cost = .{};
    var balance: u64 = 300;
    first.tick(59.75, &balance);
    try std.testing.expectEqual(300, balance);
    first.tick(0.5, &balance);
    second.tick(0.5, &balance);
    try std.testing.expectEqual(230, balance);
    first.tick(59.75, &balance);
    second.tick(59.75, &balance);
    try std.testing.expectEqual(90, balance);
}

test "an unpaid train can reach either end and only owes one bill after waiting" {
    var cost: operating.Cost = .{};
    var balance: u64 = 69;
    cost.tick(60, &balance);
    try std.testing.expectEqual(69, balance);
    try std.testing.expect(cost.canDepart(1, 3));
    try std.testing.expect(!cost.parked());
    try std.testing.expect(!cost.canDepart(0, 3));
    try std.testing.expect(!cost.canDepart(2, 3));
    try std.testing.expect(cost.parked());
    cost.tick(180, &balance);
    balance += 1;
    cost.tick(0, &balance);
    try std.testing.expectEqual(0, balance);
    try std.testing.expect(!cost.parked());
    try std.testing.expect(cost.canDepart(2, 3));
    cost.tick(59, &balance);
    try std.testing.expect(cost.canDepart(0, 3));
}

test "retirement loses only this train's riders and keeps the rest in order" {
    var w: sim.World = undefined;
    w.init(1);
    var s: sim.Service = .{
        .trains = .{ .{ .stop = 2 }, .{ .stop = 0 }, .{ .stop = 1 } },
        .train_count = 3,
    };
    s.trains[1].riders.push(.square);
    s.trains[2].riders.push(.circle);
    w.missed = 5;
    try std.testing.expect(operating.retire(&w, &s, 1));
    try std.testing.expectEqual(2, s.train_count);
    try std.testing.expectEqual(6, w.missed);
    try std.testing.expectEqual(2, s.trains[0].stop);
    try std.testing.expectEqual(1, s.trains[1].stop);
    try std.testing.expectEqual(1, s.trains[1].riders.len);
    try std.testing.expect(!operating.retire(&w, &s, 2));
    try std.testing.expectEqual(2, s.train_count);
    try std.testing.expectEqual(6, w.missed);
}

test "a quiet train waits at the platform and restarts when its minute is paid" {
    var w: sim.World = undefined;
    w.init(1);
    for (w.stationSlice()) |*station| station.spawn_timer = std.math.inf(f32);
    try std.testing.expect(w.connect(0, 1));
    w.balance = 69;
    for (0..180 * 60) |_| w.update(1.0 / 60.0);
    const train = &w.trainSlice()[0];
    try std.testing.expect(train.cost.parked());
    try std.testing.expect(!train.moving);
    try std.testing.expectEqual(69, w.balance);
    w.balance += 1;
    for (0..60) |_| w.update(1.0 / 60.0);
    try std.testing.expectEqual(0, w.balance);
    try std.testing.expect(!train.cost.parked());
    try std.testing.expect(train.moving);
}

test "a train parked at a terminal stays parked when the line extends past it" {
    // Seed 3 parks the train at 4 with 62 left. Extending 4 to 13 makes 4 an intermediate
    // stop, which used to let the train leave without paying its overdue minute.
    var w: sim.World = undefined;
    w.init(3);
    try std.testing.expect(w.connect(3, 4));
    for (0..20 * 60 * 60) |_| w.update(1.0 / 60.0);
    const train = &w.trainSlice()[0];
    try std.testing.expect(train.cost.parked());
    try std.testing.expectEqual(1, train.stop);
    try std.testing.expectEqual(62, w.balance);

    w.addBudget();
    try std.testing.expect(w.connect(4, 13));
    try std.testing.expectEqual(1, train.stop);
    try std.testing.expectEqual(37, w.balance);
    const owed_seconds = train.cost.seconds;
    try std.testing.expect(owed_seconds >= 60);
    for (0..60) |_| w.update(1.0 / 60.0);
    try std.testing.expect(train.cost.parked());
    try std.testing.expect(!train.moving);
    try std.testing.expectEqual(37, w.balance);
    try std.testing.expectEqual(owed_seconds, train.cost.seconds);

    // Paying the overdue minute releases it on the way it turned when it arrived.
    w.balance += operating.per_minute - 37;
    for (0..60) |_| w.update(1.0 / 60.0);
    try std.testing.expectEqual(0, w.balance);
    try std.testing.expect(!train.cost.parked());
    try std.testing.expect(train.moving);
    try std.testing.expectEqual(0, train.stop);
}

test "a parked train takes on nobody and draws no riders until it is paid" {
    // Seed 9 parks the train at 0 with 27 left; 0 and 7 are both circles, so nobody rides.
    // Extending 7 to 1 adds a square town, which used to fill the parked train and its towns.
    var w: sim.World = undefined;
    w.init(9);
    try std.testing.expect(w.connect(0, 7));
    for (0..1400 * 60) |_| w.update(1.0 / 60.0);
    const train = &w.services[0].trains[0];
    try std.testing.expect(train.cost.parked());
    try std.testing.expectEqual(0, train.stop);
    w.balance += 2000;
    try std.testing.expect(w.connect(7, 1));
    try std.testing.expectEqual(34, w.balance);
    // Riders already aboard stay, even one whose town no longer lies on the line.
    train.riders.push(.square);
    train.riders.push(.triangle);
    for (0..120 * 60) |_| w.update(1.0 / 60.0);
    try std.testing.expect(train.cost.parked());
    try std.testing.expectEqualSlices(sim.Shape, &.{ .square, .triangle }, train.riders.slice());
    try std.testing.expectEqual(34, w.balance);
    try std.testing.expectEqual(0, w.missed);
    for (w.stationSlice()) |*station| try std.testing.expectEqual(0, station.waiting.len);

    // Paying boards afresh: the rider for the lost town gives up, then the train leaves.
    w.balance += operating.per_minute - 34;
    for (0..60) |_| w.update(1.0 / 60.0);
    try std.testing.expectEqual(0, w.balance);
    try std.testing.expect(train.moving);
    try std.testing.expectEqualSlices(sim.Shape, &.{.square}, train.riders.slice());
    try std.testing.expectEqual(1, w.missed);
}

test "a parked train at the mine loads no ore until it is paid" {
    var w: sim.World = undefined;
    w.init(1);
    try std.testing.expect(w.connect(3, 4));
    w.balance = 0;
    const train = &w.services[0].trains[0];
    train.cost.seconds = 60;
    for (0..2 * 60) |_| w.update(1.0 / 60.0);
    try std.testing.expect(train.cost.parked());
    try std.testing.expectEqual(0, train.stop);

    w.industry.ore = 1;
    for (0..10 * 60) |_| w.update(1.0 / 60.0);
    try std.testing.expect(train.cost.parked());
    try std.testing.expect(!train.wagon.contains(.ore));
    try std.testing.expectEqual(1, w.industry.ore);

    w.balance = operating.per_minute;
    for (0..60) |_| w.update(1.0 / 60.0);
    try std.testing.expect(train.moving);
    try std.testing.expect(train.wagon.contains(.ore));
    try std.testing.expectEqual(0, w.industry.ore);
}

test "trains space out by the running fleet while others wait for funds" {
    // Two trains start at the mine. Parking the third at the factory used to let the second
    // leave with 222 units of lead, short of the 300 needed for two running trains.
    var w: sim.World = undefined;
    w.init(42);
    w.addBudget();
    try std.testing.expect(w.connect(3, 4));
    try std.testing.expect(w.addTrain());
    try std.testing.expect(w.addTrain());
    const s = &w.services[0];
    s.trains[1].cost.seconds = 60;
    w.balance = 0;
    for (0..10 * 60) |_| {
        w.update(1.0 / 60.0);
        if (s.trains[2].moving) break;
    }
    try std.testing.expect(s.trains[2].moving);
    try std.testing.expect(s.trains[1].cost.parked());
    try std.testing.expectEqual(2, s.runningCount());
    const line = &s.line.?;
    const lead = sim.World.cyclePosition(line, &s.trains[0]) -
        sim.World.cyclePosition(line, &s.trains[2]);
    try std.testing.expect(lead >= line.route.totalLength() * sim.headway_share);

    for (0..80 * 60) |_| w.update(1.0 / 60.0);
    try std.testing.expectEqual(0, s.runningCount());
    w.balance = sim.max_trains * operating.per_minute;
    w.update(1.0 / 60.0);
    try std.testing.expectEqual(0, w.balance);
    try std.testing.expectEqual(3, s.runningCount());
}

test "the README opening buys a full fleet without parking for ten minutes" {
    for (1..31) |seed| {
        var w: sim.World = undefined;
        w.init(seed);
        try std.testing.expect(w.connect(0, 3));
        try std.testing.expect(w.connect(3, 4));
        try std.testing.expect(w.connect(4, 1));
        for (0..600 * 60) |_| {
            _ = w.addTrain();
            w.update(1.0 / 60.0);
            for (w.trainSlice()) |*train| try std.testing.expect(!train.cost.parked());
        }
        try std.testing.expectEqual(sim.max_trains, w.trainSlice().len);
        try std.testing.expect(w.balance > sim.starting_budget);
    }
}
