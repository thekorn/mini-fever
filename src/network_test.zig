const std = @import("std");
const sim = @import("sim.zig");
const network = @import("network.zig");
const expect = std.testing.expect;

fn district() sim.World {
    var w = sim.World.init(1);
    w.balance = 20000;
    for (w.stationSlice()) |*s| s.spawn_timer = std.math.inf(f32);
    w.stations[0].pos = .{ 100, 100 };
    w.stations[1].pos = .{ 300, 100 };
    w.stations[2].pos = .{ 300, 400 };
    return w;
}

test "the second line opens at any stop and edits preserve exactly one interchange" {
    var w = district();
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

test "selection controls purchases and track picking without changing reach" {
    var w = district();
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
    var w = district();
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
    var w = district();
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
