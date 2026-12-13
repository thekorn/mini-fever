//! Scripted players: whole sessions played through the calls the controls make.
const std = @import("std");
const sim = @import("sim.zig");
const World = sim.World;

pub const dt = 1.0 / 60.0;

/// The opening the README suggests: Pine End, Ridge Mine, Bay Factory, Millbank.
pub fn open(w: *World) bool {
    return w.connect(0, 3) and w.connect(3, 4) and w.connect(4, 1);
}

/// Plays until `seconds` of game time have passed, buying each train as soon as the
/// balance covers it.
pub fn play(w: *World, seconds: f32) void {
    while (w.elapsed < seconds) {
        _ = w.addTrain();
        w.update(dt);
    }
}

test "the suggested opening still carries riders after fifteen minutes" {
    for (1..11) |seed| {
        errdefer std.debug.print("world seed {d}\n", .{seed});
        var w: World = undefined;
        w.init(seed);
        try std.testing.expect(open(&w));
        play(&w, 600);
        const earlier = w.delivered;
        play(&w, 900);
        // One train alone carries about 20 riders a minute.
        try std.testing.expect(w.delivered - earlier > 100);
        for (w.stationSlice(), 0..) |st, i| {
            const reachable = w.reach(i);
            for (st.waiting.slice()) |dest| try std.testing.expect(reachable.contains(dest));
        }
    }
}

/// Buys a train for whichever line has fewer, as soon as the balance covers it.
fn buyForEitherLine(w: *World) void {
    for (0..2) |i| {
        w.selected = if (w.services[0].train_count <= w.services[1].train_count) i else 1 - i;
        if (w.addTrain()) return;
    }
}

test "a second line to Highmoor carries more riders and its trains keep running" {
    for (1..11) |seed| {
        errdefer std.debug.print("world seed {d}\n", .{seed});
        var w: World = undefined;
        w.init(seed);
        try std.testing.expect(open(&w));
        // T2 Millbank to Highmoor, opened as soon as the balance allows. Riders between
        // Highmoor and Pine End have to change at Millbank.
        var opened = false;
        var earlier: u32 = 0;
        while (w.elapsed < 900) {
            if (!opened) {
                w.selected = 1;
                opened = w.connect(1, 2);
            } else buyForEitherLine(&w);
            w.update(dt);
            if (earlier == 0 and w.elapsed >= 600) earlier = w.delivered;
        }
        try std.testing.expectEqual(sim.max_trains, w.services[0].train_count);
        try std.testing.expectEqual(sim.max_trains, w.services[1].train_count);
        // Three trains on the first line alone carry about 300 riders in five minutes.
        try std.testing.expect(w.delivered - earlier > 350);
        // Highmoor is on the second line only.
        try std.testing.expect(w.stations[2].light.level() >= 3);
        for (&w.services) |*service| {
            for (service.trainSlice()) |train| try std.testing.expect(!train.cost.parked());
        }
        for (w.stationSlice(), 0..) |st, i| {
            const reachable = w.reach(i);
            for (st.waiting.slice()) |dest| try std.testing.expect(reachable.contains(dest));
        }
    }
}
