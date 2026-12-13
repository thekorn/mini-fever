const std = @import("std");
const sim = @import("sim.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const expect = std.testing.expect;

fn district(w: *sim.World) void {
    w.init(1);
    w.balance = 20000;
    for (w.stationSlice()) |*s| s.spawn_timer = std.math.inf(f32);
    w.stations[0].pos = .{ 100, 100 };
    w.stations[1].pos = .{ 300, 100 };
    w.stations[2].pos = .{ 300, 400 };
}

test "the second line opens at any stop and edits preserve exactly one interchange" {
    var w: sim.World = undefined;
    district(&w);
    try expect(w.connect(0, 1));
    try expect(w.connect(1, 3));
    try expect(!network.canStartAt(&w, 1));
    w.selected = 1;
    try expect(network.canStartAt(&w, 1));
    const balance = w.balance;
    try expect(!w.connect(0, 3));
    try expect(!w.connect(2, 4));
    try expect(w.balance == balance);
    try expect(w.connectionCost(2, 1) == 300 + sim.train_price);
    try expect(w.connect(2, 1));
    try expect(w.balance == balance - 300 - sim.train_price);
    try expect(network.interchange(&w) == 1);
    const second = &w.services[1];
    try expect(network.keepsInterchange(&w, second, 1, 0));
    try expect(!network.keepsInterchange(&w, second, 1, 4));
    try expect(!network.keepsInterchange(&w, second, 2, 0));
    try expect(!w.connect(2, 0));
    try expect(!w.connect(3, 1));
    try expect(w.connect(1, 4));
    w.selected = 0;
    try expect(!w.connect(0, 2));
    try expect(!w.connect(4, 3));
}

// Pair a valid stop with a missing one when opening and extending each line. Rejection must
// happen before pricing the missing leg or changing either service.
test "connections to a station that does not exist are refused in either position" {
    var w: sim.World = undefined;
    district(&w);
    const missing = [_]usize{ w.station_count, w.station_count + 1, std.math.maxInt(usize) };
    try expectRefused(&w, 0, &missing);
    try expect(w.connect(0, 1));
    try expectRefused(&w, 0, &missing);
    try expectRefused(&w, 1, &missing);
    w.selected = 1;
    try expectRefused(&w, 1, &missing);
    try expect(w.connect(1, 2));
    try expectRefused(&w, 2, &missing);
    try expect(network.interchange(&w) == 1);
}

fn expectRefused(w: *sim.World, valid: usize, missing: []const usize) !void {
    try expect(network.canStartAt(w, valid));
    const balance = w.balance;
    const services = w.services;
    for (missing) |index| {
        try expect(!w.canConnect(valid, index));
        try expect(!w.canConnect(index, valid));
        try expect(!w.connect(valid, index));
        try expect(!w.connect(index, valid));
    }
    try expect(w.balance == balance);
    for (&w.services, &services) |*after, *service| {
        try expect(after.train_count == service.train_count);
        try expect((after.line == null) == (service.line == null));
        if (after.line) |*line| {
            try std.testing.expectEqualSlices(usize, service.line.?.stopSlice(), line.stopSlice());
        }
    }
}

test "selection controls purchases and track picking without changing reach" {
    var w: sim.World = undefined;
    district(&w);
    try expect(w.connect(0, 1));
    w.selected = 1;
    try expect(w.connect(1, 2));
    try expect(network.lineAt(&w, .{ 200, 100 }, 24) == 0);
    try expect(network.lineAt(&w, .{ 300, 100 }, 24) == 1);
    try expect(network.lineAt(&w, .{ 100, 200 }, 24) == null);
    try expect(w.addTrain() and w.addTrain() and !w.addTrain());
    try expect(w.services[0].train_count == 1);
    try expect(w.services[1].train_count == sim.max_trains);
    try expect(!network.reach(&w, 0).contains(.circle));
    try expect(network.reach(&w, 0).contains(.triangle));
    try expect(network.reach(&w, 2).contains(.circle));
    try expect(network.reach(&w, 7).count() == 0);
    w.selected = 0;
    try expect(network.lineAt(&w, .{ 300, 100 }, 24) == 0);
    try expect(w.addTrain());
    w.disconnect();
    try expect(network.interchange(&w) == null);
    try expect(network.reach(&w, 0).count() == 0);
    try expect(!network.reach(&w, 2).contains(.circle));
    try expect(w.services[1].train_count == sim.max_trains);
    try expect(!w.connect(0, 4));
}

test "a two-leg ride earns one fare and one delivery only at the final town" {
    var w: sim.World = undefined;
    district(&w);
    try expect(w.connect(0, 1));
    w.selected = 1;
    try expect(w.connect(2, 1));
    // The empty trains incur the same running costs during this trip.
    var empty = w;
    w.stations[0].waiting.push(.triangle);
    var changed = false;
    var boarded = false;
    for (0..60 * 30) |_| {
        w.update(1.0 / 60.0);
        empty.update(1.0 / 60.0);
        if (w.delivered != 0) break;
        try expect(w.balance == empty.balance);
        if (w.stations[1].waiting.len == 1) changed = true;
        if (w.services[1].trains[0].riders.len == 1) boarded = true;
    }
    try expect(changed and boarded);
    try expect(w.delivered == 1 and w.missed == 0);
    try expect(w.balance == empty.balance + sim.fare);
    try expect(w.stations[2].transactions[0].amount == sim.fare);
}

test "two full trains drain a full interchange without losing or duplicating riders" {
    var w: sim.World = undefined;
    district(&w);
    try expect(w.connect(0, 1));
    w.selected = 1;
    try expect(w.connect(2, 1));
    for (0..sim.train_capacity) |_| {
        w.services[0].trains[0].riders.push(.triangle);
        w.services[1].trains[0].riders.push(.circle);
    }
    for (0..sim.station_capacity) |_| w.stations[1].waiting.push(.circle);
    const total = 2 * sim.train_capacity + sim.station_capacity;
    for (0..60 * 120) |_| {
        w.update(1.0 / 60.0);
        const waiting = w.stations[1].waiting.len;
        const riding = w.services[0].trains[0].riders.len + w.services[1].trains[0].riders.len;
        try expect(waiting + riding + w.delivered == total);
        if (w.delivered == total) break;
    }
    try expect(w.delivered == total and w.missed == 0);
}

// Squares wait at the mine to change onto T2, then T2 is removed. They give up once, when it
// is removed, so both lines keep carrying riders instead of blocking on them.
test "transfers stranded at the mine give up once instead of blocking both lines" {
    var w: sim.World = undefined;
    w.init(42);
    for (0..8) |_| w.addBudget();
    try expect(w.connect(0, 3));
    w.selected = 1;
    try expect(w.connect(3, 1));
    const mine = &w.stations[3];
    while (!mine.waiting.full()) mine.waiting.push(.square);
    const missed = w.missed;
    const delivered = w.delivered;
    w.disconnect();
    try expect(w.missed == missed + sim.station_capacity);
    try expect(mine.waiting.len == 0);
    try expect(w.connect(3, 2));
    try expect(w.missed == missed + sim.station_capacity);
    for (0..60 * 600) |_| w.update(1.0 / 60.0);
    try expect(w.delivered > delivered);
}

// T2 runs 2 to 1 with two trains. Once both are parked, T2 keeps its track but draws nobody:
// a circle-town rider for the triangle town 2 is not taken onto T1 to change, and waits at
// home. Paying one minute resumes one T2 train, which alone carries the rider onward.
test "a line carries riders while any train runs and none while all are parked" {
    var w: sim.World = undefined;
    district(&w);
    try expect(w.connect(0, 1));
    w.selected = 1;
    try expect(w.connect(2, 1));
    try expect(w.addTrain());
    w.balance = 0;
    const trains = w.services[1].trains[0..2];
    for (trains) |*train| train.cost = .{ .seconds = 60, .waiting = true };
    try expect(network.carrier(&w, 1) == null);
    try expect(network.serves(&w, 1, 2));
    try expect(!network.boards(&w, 2));
    try expect(!network.reach(&w, 0).contains(.triangle));
    w.stations[0].waiting.push(.triangle);
    run(&w, 10);
    try std.testing.expectEqualSlices(sim.Shape, &.{.triangle}, w.stations[0].waiting.slice());
    try expect(w.services[0].trains[0].riders.len == 0);
    try expect(w.missed == 0);

    w.balance = operating.per_minute;
    run(&w, 1);
    try expect(w.balance == 0);
    try expect(!trains[0].cost.parked());
    try expect(trains[1].cost.parked());
    try expect(network.carrier(&w, 1) != null);
    try expect(network.reach(&w, 0).contains(.triangle));
    for (0..60 * 45) |_| {
        w.update(1.0 / 60.0);
        if (w.delivered == 1) break;
    }
    try expect(w.delivered == 1);
    try expect(w.missed == 0);
    try expect(trains[1].cost.parked());
}

fn run(w: *sim.World, seconds: u32) void {
    for (0..seconds * 60) |_| w.update(1.0 / 60.0);
}

// T2 keeps its track after its only train retires, but must carry nobody: no rider spawns for,
// changes onto or waits at a workplace for a line without trains. A copy of the world that
// removes T2 at the same moment is the reference, so both must deliver and lose the same riders.
// Buying a train again restores T2. Hubs 3, 4 and 7 are a mine, a factory and a town.
test "a line whose last train retired carries nobody until a train is bought" {
    for ([_]usize{ 3, 4, 7 }) |hub| {
        errdefer std.debug.print("hub {d}\n", .{hub});
        var w: sim.World = undefined;
        w.init(42);
        for (0..8) |_| w.addBudget();
        try expect(w.connect(0, hub));
        try expect(w.connect(hub, 2));
        w.selected = 1;
        try expect(w.connect(hub, 1));
        // Riders for Millbank are already waiting and riding when the train retires.
        run(&w, 120);
        try expect(network.reach(&w, 0).contains(.square));
        var removed = w;
        removed.disconnect();
        try expect(operating.retire(&w, &w.services[1], 0));
        try expect(w.missed == removed.missed);
        try expect(network.serves(&w, 1, 1));
        try expect(!network.boards(&w, 1));
        try expect(!network.reach(&w, 0).contains(.square));
        if (!w.stations[hub].shape.city()) {
            for (w.stations[hub].waiting.slice()) |dest| try expect(dest != .square);
        }
        run(&w, 480);
        run(&removed, 480);
        const delivered = w.delivered;
        // Minutes 10 to 30.
        run(&w, 1200);
        run(&removed, 1200);
        try expect(w.delivered - delivered > 300);
        try expect(w.delivered == removed.delivered);
        try expect(w.missed == removed.missed);
        try expect(w.balance == removed.balance);

        const millbank = w.stations[1].light.points;
        try expect(w.addTrain());
        try expect(network.reach(&w, 0).contains(.square));
        run(&w, 300);
        try expect(w.stations[1].light.points > millbank);
    }
}
