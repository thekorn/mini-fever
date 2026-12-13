const std = @import("std");
const sim = @import("sim.zig");
const Economy = @import("Economy.zig");
const Terrain = @import("Terrain.zig");
const World = sim.World;
const Route = sim.Route;
const Shape = sim.Shape;
const Vec2 = sim.Vec2;
const length = sim.length;
const starting_budget = sim.starting_budget;
const train_price = sim.train_price;
const fare = sim.fare;
const goods_price = sim.goods_price;
const world_size = sim.world_size;
const world_min = sim.world_min;
const train_capacity = sim.train_capacity;
const board_interval = sim.board_interval;
const platform_gap = sim.platform_gap;
const max_trains = sim.max_trains;

// Prices, travel times and platform directions in the line tests use known distances.
fn fixedWorld(w: *World) void {
    w.init(1);
    w.stations[0].pos = .{ 300, 520 };
    w.stations[1].pos = .{ 980, 230 };
    w.stations[2].pos = .{ 1150, 180 };
    w.stations[3].pos = .{ 155, 320 };
    w.stations[4].pos = .{ 480, 180 };
}

fn quietWorld(w: *World) void {
    fixedWorld(w);
    for (w.stationSlice()) |*s| s.spawn_timer = std.math.inf(f32);
}

fn run(w: *World, seconds: f32) void {
    const dt = 1.0 / 60.0;
    var t: f32 = 0;
    while (t < seconds) : (t += dt) w.update(dt);
}

// Stops are dry, distinct and inside their areas, and both openings fit the starting budget.
fn expectPlayable(generated: World) !void {
    var w = generated;
    var counts = std.EnumArray(Shape, usize).initFill(0);
    for (w.stationSlice(), 0..) |st, i| {
        counts.getPtr(st.shape).* += 1;
        try std.testing.expect(@reduce(.And, st.pos >= world_min));
        try std.testing.expect(@reduce(.And, st.pos <= world_min + world_size));
        try std.testing.expect(w.terrain.onLand(st.pos, 60));
        for (w.stations[0..i]) |other| try std.testing.expect(length(st.pos - other.pos) >= 260);
        try std.testing.expectEqual(i >= 5, st.regional);
        if (!st.regional) {
            try std.testing.expect(@reduce(.And, st.pos >= Vec2{ 90, 150 }));
            try std.testing.expect(@reduce(.And, st.pos <= Vec2{ 1190, 600 }));
        }
    }
    for ([_]Shape{ .circle, .square, .triangle }) |shape| {
        try std.testing.expectEqual(4, counts.get(shape));
    }
    try std.testing.expectEqual(1, counts.get(.mine));
    try std.testing.expectEqual(1, counts.get(.factory));
    var passenger = w;
    try std.testing.expect(passenger.connect(0, 1));
    try std.testing.expectEqual(1, passenger.services[0].train_count);
    try std.testing.expect(w.connect(0, 3));
    try std.testing.expect(w.connect(3, 4));
    try std.testing.expect(w.connect(4, 1));
    try std.testing.expectEqual(1, w.services[0].train_count);
    try std.testing.expect(w.balance >= 300);
}

fn expectSameStops(a: *const World, b: *const World) !void {
    for (a.stations, b.stations) |first, second| {
        try std.testing.expectEqual(first.pos, second.pos);
        try std.testing.expectEqual(first.shape, second.shape);
        try std.testing.expectEqual(first.spawn_timer, second.spawn_timer);
    }
}

// Seed 9744 needs 24 regions before its stations fit, the most among the first 20,000 seeds.
// One region fewer must give the fallback map, and it must play like a generated one.
test "a seed whose regions keep failing falls back to a fixed playable map" {
    const seed = 9744;
    var ordinary: World = undefined;
    ordinary.init(seed);
    try std.testing.expect(ordinary.terrain.river_count + ordinary.terrain.hill_count > 0);
    var exact: World = undefined;
    exact.initBounded(seed, 24);
    try std.testing.expectEqualSlices(bool, &ordinary.terrain.water, &exact.terrain.water);
    try expectSameStops(&ordinary, &exact);

    var fallback: World = undefined;
    fallback.initBounded(seed, 23);
    var replay: World = undefined;
    replay.initBounded(seed, 23);
    try std.testing.expectEqual(seed, fallback.seed);
    try expectSameStops(&fallback, &replay);
    try std.testing.expect(length(fallback.stations[0].pos - ordinary.stations[0].pos) > 0);
    // The layout is fixed and dry, while the seed still varies when riders appear.
    var other: World = undefined;
    other.initBounded(seed + 1, 0);
    for (fallback.stations, other.stations) |first, second| {
        try std.testing.expectEqual(first.pos, second.pos);
    }
    try std.testing.expect(fallback.stations[0].spawn_timer != other.stations[0].spawn_timer);
    try std.testing.expectEqual(0, std.mem.countScalar(bool, &fallback.terrain.water, true));
    try std.testing.expectEqual(0, fallback.terrain.river_count);
    try std.testing.expectEqual(fallback.station_count, fallback.town.station_count);
    try expectPlayable(fallback);

    // Freight runs on the fallback map: the mine ships ore and the factory makes goods.
    var w = fallback;
    try std.testing.expect(w.connect(0, 3));
    try std.testing.expect(w.connect(3, 4));
    try std.testing.expect(w.connect(4, 1));
    run(&w, 240);
    try std.testing.expect(w.industry.mined > 0);
    try std.testing.expect(w.industry.made > 0);
    try std.testing.expect(w.delivered > 0);
}

test "a seed reproduces the region and changing it moves the district and outlying stops" {
    var a: World = undefined;
    a.init(42);
    var replay: World = undefined;
    replay.init(a.seed);
    var b: World = undefined;
    b.init(43);
    try std.testing.expectEqualSlices(bool, &a.terrain.water, &replay.terrain.water);
    try std.testing.expect(!std.mem.eql(bool, &a.terrain.water, &b.terrain.water));
    try std.testing.expectEqual(a.terrain.river_count, replay.terrain.river_count);
    for (0..a.terrain.river_count) |i| {
        const river = a.terrain.rivers[i].slice();
        const same = replay.terrain.rivers[i].slice();
        try std.testing.expectEqual(river.len, same.len);
        for (river, same) |p, q| try std.testing.expectEqual(p, q);
    }
    for (a.stations, replay.stations, b.stations) |first, same, other| {
        try std.testing.expectEqual(first.pos, same.pos);
        try std.testing.expect(length(first.pos - other.pos) > 0);
    }
}

// The browser and native builds must agree on what a seed means. These values come from x86_64
// builds, which always drew 64-bit indices; wasm32 drew 32-bit ones and flooded 551 cells for
// seed 42. Seed 9744 discards 23 regions first, so it covers many draws in a row.
test "a seed generates the same region on every target" {
    const Fixture = struct { seed: u64, wet: usize, rivers: usize, hills: usize };
    const fixtures = [_]Fixture{
        .{ .seed = 0, .wet = 839, .rivers = 5, .hills = 7 },
        .{ .seed = 1, .wet = 371, .rivers = 1, .hills = 10 },
        .{ .seed = 42, .wet = 340, .rivers = 2, .hills = 3 },
        .{ .seed = 9744, .wet = 758, .rivers = 6, .hills = 11 },
    };
    for (fixtures) |fixture| {
        errdefer std.debug.print("world seed {d}\n", .{fixture.seed});
        var w: World = undefined;
        w.init(fixture.seed);
        try std.testing.expectEqual(fixture.wet, std.mem.countScalar(bool, &w.terrain.water, true));
        try std.testing.expectEqual(fixture.rivers, w.terrain.river_count);
        try std.testing.expectEqual(fixture.hills, w.terrain.hill_count);
    }
}

// Each town on the line offers two destinations, so every rider is one draw from the rider
// generator. The order comes from x86_64 builds; a 32-bit draw on wasm32 gives another order.
test "riders choose their towns in the same order on every target" {
    var w: World = undefined;
    quietWorld(&w);
    w.balance = 30000;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(w.connect(1, 2));
    // Trigger one arrival per town without advancing the train's boarding timer.
    w.rng = .init(42);
    for (0..8) |_| {
        for (w.stations[0..3]) |*s| s.spawn_timer = 0;
        w.update(0);
    }
    try std.testing.expectEqualSlices(Shape, &.{
        .triangle, .square, .triangle, .triangle, .triangle, .square, .triangle, .square,
    }, w.stations[0].waiting.slice());
    try std.testing.expectEqualSlices(Shape, &.{
        .triangle, .circle, .circle, .circle, .circle, .triangle, .triangle, .circle,
    }, w.stations[1].waiting.slice());
    try std.testing.expectEqualSlices(Shape, &.{
        .square, .square, .circle, .square, .square, .square, .square, .square,
    }, w.stations[2].waiting.slice());
    try std.testing.expectEqual(0, w.missed);
}

// The town is laid out once, so it must come from the stations the world finally kept, not from
// a placement attempt that failed. Every block has to clear the corridors between those stations.
test "town blocks keep clear of every corridor between the placed stations" {
    for (0..20) |seed| {
        var w: World = undefined;
        w.init(seed);
        const stations = w.stations[0..w.station_count];
        try std.testing.expectEqual(w.station_count, w.town.station_count);
        var blocks: usize = 0;
        for (0..w.station_count) |i| {
            for (w.town.stationBlocks(i)) |block| {
                for (stations, 0..) |a, k| for (stations[k + 1 ..]) |b| {
                    const corridor = Route.octilinear(a.pos, b.pos);
                    try std.testing.expect(corridor.distanceTo(block.pos) >= 24);
                };
                blocks += 1;
            }
        }
        // An empty town would pass the corridor check, so require a real one.
        try std.testing.expect(blocks > 50);
    }
}

test "generated regions keep dry distinct stops and affordable passenger and freight openings" {
    try std.testing.expectEqual(Vec2{ 3840, 2160 }, world_size);
    const last = Terrain.position(Terrain.cols * Terrain.rows - 1);
    try std.testing.expectEqual(world_min + world_size, last);
    var inland_lakes: usize = 0;
    var between_coasts: usize = 0;
    var no_rivers: usize = 0;
    var many_rivers: usize = 0;
    for (0..1000) |seed| {
        errdefer std.debug.print("world seed {d}\n", .{seed});
        var w: World = undefined;
        w.init(seed);
        const water = &w.terrain.water;
        var west: usize = 0;
        var east: usize = 0;
        for (0..Terrain.rows) |y| {
            west += @intFromBool(water[y * Terrain.cols]);
            east += @intFromBool(water[(y + 1) * Terrain.cols - 1]);
        }
        const north = std.mem.countScalar(bool, water[0..Terrain.cols], true);
        const south = std.mem.countScalar(bool, water[water.len - Terrain.cols ..], true);
        if (west + east + north + south == 0) {
            if (std.mem.countScalar(bool, water, true) > 20) inland_lakes += 1;
        }
        if (west > 8 and east > 8 and north < 10 and south < 10) between_coasts += 1;
        if (w.terrain.river_count == 0) no_rivers += 1;
        if (w.terrain.river_count >= 5) many_rivers += 1;
        try expectPlayable(w);
    }
    // These layouts should recur in ordinary play, not just on a single lucky seed.
    try std.testing.expect(inland_lakes >= 30);
    try std.testing.expect(between_coasts > 0);
    try std.testing.expect(no_rivers >= 50);
    try std.testing.expect(many_rivers >= 100);
}

test "budget charges the bent leg and first train together, then only new track" {
    var w: World = undefined;
    fixedWorld(&w);
    // 390 straight units and 290 diagonal steps, rounded up once.
    const opening = 801 + train_price;
    try std.testing.expectEqual(opening, w.connectionCost(0, 1));
    w.balance = opening - 1;
    try std.testing.expect(!w.connect(0, 1));
    try std.testing.expectEqual(opening - 1, w.balance);
    try std.testing.expectEqual(0, w.stations[1].transactions[0].amount);
    try std.testing.expect(w.services[0].line == null and w.services[0].train_count == 0);
    w.balance += 1;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expectEqual(0, w.balance);
    try std.testing.expectEqual(-opening, w.stations[1].transactions[0].amount);

    const before = w.services[0].trains[0];
    w.balance = 260;
    try std.testing.expect(!w.connect(3, 0));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1 }, w.services[0].line.?.stopSlice());
    try std.testing.expectEqual(before, w.services[0].trains[0]);
    try std.testing.expectEqual(260, w.balance);
    w.balance += 1;
    try std.testing.expect(w.connect(3, 0));
    try std.testing.expectEqual(0, w.balance);
    try std.testing.expectEqual(-261, w.stations[3].transactions[0].amount);

    w.balance = train_price - 1;
    try std.testing.expect(!w.addTrain());
    try std.testing.expectEqual(1, w.services[0].train_count);
    try std.testing.expectEqual(train_price - 1, w.balance);
    w.balance += 1;
    try std.testing.expect(w.addTrain());
    try std.testing.expectEqual(0, w.balance);
    const platform = w.services[0].line.?.stops[w.services[0].trains[1].stop];
    try std.testing.expectEqual(-train_price, w.stations[platform].transactions[0].amount);
}

// Summing the drawn f32 segments put these legs on a whole unit one way and just past it the
// other, so a purchase cost one unit more from one end. Each is just past the unit.
test "track price is the same from either end" {
    const Case = struct { seed: u64, a: usize, b: usize, track: u64 };
    const cases = [_]Case{
        .{ .seed = 982, .a = 3, .b = 8, .track = 1473 },
        .{ .seed = 347, .a = 2, .b = 8, .track = 1689 },
        .{ .seed = 1323, .a = 3, .b = 6, .track = 1294 },
    };
    const balance = 3000;
    for (cases) |case| {
        var forward: World = undefined;
        forward.init(case.seed);
        var reverse: World = undefined;
        reverse.init(case.seed);
        try std.testing.expectEqual(case.track, forward.trackCost(case.a, case.b));
        try std.testing.expectEqual(case.track, forward.trackCost(case.b, case.a));
        forward.balance = balance;
        reverse.balance = balance;
        try std.testing.expect(forward.connect(case.a, case.b));
        try std.testing.expect(reverse.connect(case.b, case.a));
        try std.testing.expectEqual(balance - case.track - train_price, forward.balance);
        try std.testing.expectEqual(forward.balance, reverse.balance);
    }

    // Exact positions whose lengths sit just below, on, and just above a whole unit.
    var w: World = undefined;
    fixedWorld(&w);
    const start: Vec2 = .{ 155, 320 };
    const Leg = struct { offset: Vec2, track: u64 };
    const legs = [_]Leg{
        // 100 straight and 408 diagonal: 676.9991.
        .{ .offset = .{ 508, 408 }, .track = 677 },
        // 31 straight and 169 diagonal: 270.0016.
        .{ .offset = .{ -169, 200 }, .track = 271 },
        .{ .offset = .{ 300, 0 }, .track = 300 },
        .{ .offset = .{ 0, -300.03125 }, .track = 301 },
    };
    for (legs) |leg| {
        w.stations[0].pos = start;
        w.stations[1].pos = start + leg.offset;
        try std.testing.expectEqual(leg.track, w.trackCost(0, 1));
        try std.testing.expectEqual(leg.track, w.trackCost(1, 0));
    }
}

test "towns wait for service and the line can reach them all" {
    var w: World = undefined;
    w.init(7);
    w.balance = 30000;
    run(&w, 60);
    try std.testing.expectEqual(0, w.missed);
    for (w.stationSlice(), 0..) |st, i| {
        try std.testing.expectEqual(0, st.waiting.len);
        if (i > 0) try std.testing.expect(w.connect(i - 1, i));
    }
    run(&w, 3);
    for (w.stationSlice()) |st| {
        if (st.regional) try std.testing.expect(st.waiting.len > 0);
    }
}

test "workers, ore and goods share a line with a full passenger train" {
    var w: World = undefined;
    quietWorld(&w);
    for (0..train_capacity) |_| w.stations[0].waiting.push(.square);
    try std.testing.expect(w.connect(0, 3));
    try std.testing.expect(w.connect(3, 4));
    try std.testing.expect(w.connect(4, 1));
    const remaining = starting_budget - train_price - 261 - 383 - 521;
    run(&w, 3);
    try std.testing.expectEqual(remaining, w.balance);
    try std.testing.expect(w.services[0].trains[0].wagon.contains(.miner));
    try std.testing.expect(w.services[0].trains[0].wagon.contains(.maker));
    try std.testing.expectEqual(train_capacity, w.services[0].trains[0].riders.len);
    run(&w, 11);
    try std.testing.expect(w.industry.factory_time > 0);
    try std.testing.expectEqual(remaining + 2 * fare, w.balance);
    try std.testing.expectEqual(fare, w.stations[3].transactions[0].amount);
    try std.testing.expectEqual(fare, w.stations[4].transactions[0].amount);
    try std.testing.expectEqual(0, w.industry.made);
    try std.testing.expectEqual(2, w.services[0].trains[0].stop);
    try std.testing.expect(!w.services[0].trains[0].moving);
    run(&w, 12);
    try std.testing.expectEqual(1, w.stations[1].goods_received);
    try std.testing.expectEqual(goods_price, w.stations[1].transactions[0].amount);
    try std.testing.expectEqual(fare, w.stations[1].transactions[1].amount);
    try std.testing.expectEqual(train_capacity, w.delivered);
    try std.testing.expectEqual(remaining + (2 + train_capacity) * fare + goods_price, w.balance);
    // Six riders and a crate worth four of them light Millbank. Workers light nothing.
    try std.testing.expectEqual(train_capacity + 4, w.stations[1].light.points);
    try std.testing.expectEqual(1, @import("Light.zig").totalLevels(w.stationSlice()));
    try std.testing.expectEqual(0, w.missed);
}

test "a ready-only line leaves the factory without its crate and delivers riders sooner" {
    var arrived: [2]f64 = undefined;
    var crates: [2]u32 = undefined;
    const policies = [_]@import("freight.zig").Policy{ .wait, .ready_only };
    for (policies, &arrived, &crates) |policy, *at, *goods| {
        var w: World = undefined;
        quietWorld(&w);
        for (0..train_capacity) |_| w.stations[0].waiting.push(.square);
        try std.testing.expect(w.connect(0, 3) and w.connect(3, 4) and w.connect(4, 1));
        w.services[0].freight = policy;
        run(&w, 14);
        const t = &w.services[0].trains[0];
        // Both workers got off either way. Only the waiting train brought the ore along, so
        // only its factory has a shift running; the other left the ore at the mine.
        try std.testing.expectEqual(policy == .wait, w.industry.factory_time > 0);
        try std.testing.expectEqual(@as(u8, if (policy == .wait) 0 else 1), w.industry.ore);
        try std.testing.expectEqual(policy == .wait, t.stop == 2 and !t.moving);
        const expected_load: ?Economy.Load = if (policy == .wait) .goods else null;
        try std.testing.expectEqual(expected_load, t.holding_for);
        try runUntil(&w, struct {
            fn done(world: *const World) bool {
                return world.delivered == train_capacity;
            }
        }.done);
        at.* = w.elapsed;
        // Riders get off before the wagon is unloaded.
        run(&w, 1);
        goods.* = w.stations[1].goods_received;
    }
    try std.testing.expectEqual([2]u32{ 1, 0 }, crates);
    // The waiting train holds through a three-second shift at the mine and five at the factory.
    try std.testing.expect(arrived[0] - arrived[1] > 5);
}

test "a mine fills up until the factory joins, even with three trains" {
    var w: World = undefined;
    w.init(9);
    w.addBudget();
    try std.testing.expectEqual(starting_budget + 1000, w.balance);
    try std.testing.expect(w.connect(3, 0));
    try std.testing.expect(w.addTrain());
    try std.testing.expect(w.addTrain());
    run(&w, 60);
    try std.testing.expectEqual(Economy.capacity, w.industry.ore);
    try std.testing.expectEqual(0, w.stations[0].goods_received);
    try std.testing.expect(w.connect(0, 4));
    run(&w, 90);
    try std.testing.expect(w.stations[0].goods_received > 4);
    try std.testing.expectEqual(0, w.delivered);
    for (w.stationSlice()) |s| {
        if (!s.shape.city()) try std.testing.expectEqual(0, s.waiting.len);
        for (s.waiting.slice()) |dest| try std.testing.expect(dest.city());
    }
}

test "routes use only horizontal, vertical, and diagonal segments" {
    const r = Route.octilinear(.{ 0, 0 }, .{ 100, -40 });
    try std.testing.expectEqual(4, r.len);
    try std.testing.expectEqual(Vec2{ 100, -40 }, r.points[3]);
    for (1..r.len) |i| {
        const d = @abs(r.points[i] - r.points[i - 1]);
        try std.testing.expect(d[0] < 0.001 or d[1] < 0.001 or @abs(d[0] - d[1]) < 0.001);
    }
    try std.testing.expectApproxEqAbs(60 + 40 * @sqrt(2.0), r.totalLength(), 0.001);
    try std.testing.expectEqual(Vec2{ 30, 0 }, r.sample(30).pos);

    // A pure diagonal or straight connection has no zero-length segments.
    try std.testing.expectEqual(2, Route.octilinear(.{ 0, 0 }, .{ 50, 50 }).len);
    try std.testing.expectEqual(2, Route.octilinear(.{ 0, 0 }, .{ 0, 80 }).len);
}

test "the train carries everyone both ways, over several trips when it is full" {
    var w: World = undefined;
    quietWorld(&w);
    for (0..8) |_| w.stations[0].waiting.push(.square);
    for (0..2) |_| w.stations[1].waiting.push(.circle);
    try std.testing.expect(w.connect(0, 1));

    // One trip carries at most a train's capacity.
    run(&w, 6);
    try std.testing.expectEqual(2, w.stations[0].waiting.len);
    try std.testing.expectEqual(6, w.services[0].trains[0].riders.len);

    run(&w, 60);
    try std.testing.expectEqual(10, w.delivered);
    try std.testing.expectEqual(0, w.stations[0].waiting.len);
    try std.testing.expectEqual(0, w.stations[1].waiting.len);
    try std.testing.expectEqual(0, w.services[0].trains[0].riders.len);
}

test "only one line, between two different stations" {
    var w: World = undefined;
    quietWorld(&w);
    w.balance = 3000;
    try std.testing.expect(!w.connect(0, 0));
    try std.testing.expect(w.connect(1, 0));
    try std.testing.expect(!w.connect(0, 1));
    w.disconnect();
    try std.testing.expect(w.connect(0, 1));
}

/// Opens a line from `from` to `to` whose train stays at `from`, unpaid, so riders pile up
/// at `to` while a train still serves it. A line without trains would send no riders.
fn parkedLine(w: *World, from: usize, to: usize) !void {
    try std.testing.expect(w.connect(from, to));
    w.balance = 0;
    w.services[w.selected].trains[0].cost.seconds = 60;
}

test "riders want only towns the line reaches, and a full station turns them away" {
    var w: World = undefined;
    w.init(7);
    // Nobody collects them.
    try parkedLine(&w, 1, 0);
    run(&w, 120);
    try std.testing.expect(w.services[0].trains[0].cost.parked());
    try std.testing.expect(w.stations[0].waiting.full());
    try std.testing.expect(w.missed > 0);
    for (w.stations[0].waiting.slice()) |dest| try std.testing.expectEqual(.square, dest);
    try std.testing.expectEqual(0, w.stations[2].waiting.len);
}

test "a rider whose town left the line gives up their place to a new one" {
    var w: World = undefined;
    fixedWorld(&w);
    for (0..sim.station_capacity) |_| w.stations[0].waiting.push(.triangle);
    try parkedLine(&w, 1, 0);
    run(&w, 10);
    const board = w.stations[0].waiting.slice();
    const arrived = std.mem.countScalar(Shape, board, .square);
    try std.testing.expect(arrived > 0);
    try std.testing.expectEqual(sim.station_capacity, board.len);
    try std.testing.expectEqual(arrived, w.missed);

    // A town the line reaches again keeps its riders. The train stays parked.
    w.balance = 2000;
    try std.testing.expect(w.connect(0, 2));
    w.balance = 0;
    run(&w, 10);
    const remaining = std.mem.countScalar(Shape, w.stations[0].waiting.slice(), .triangle);
    try std.testing.expectEqual(sim.station_capacity - arrived, remaining);
}

test "riders bound for a town cut off by a moved line end get off and give up" {
    const endpoint = @import("endpoint.zig");
    var w: World = undefined;
    quietWorld(&w);
    w.balance = 5000;
    try std.testing.expect(w.connect(0, 1) and w.connect(1, 2));
    const s = &w.services[0];
    s.trains[0].riders.push(.triangle);
    s.trains[0].riders.push(.square);
    s.trains[0].riders.push(.triangle);
    // Station 5 is a square town, so no triangle remains on the line.
    try std.testing.expect(endpoint.move(&w, s, 2, 5));
    run(&w, 2);
    try std.testing.expectEqual(2, w.missed);
    try std.testing.expectEqualSlices(Shape, &.{.square}, s.trains[0].riders.slice());
    run(&w, 30);
    try std.testing.expectEqual(1, w.delivered);
    try std.testing.expectEqual(2, w.missed);
}

test "the line grows only from an end, to a station not yet on it" {
    var w: World = undefined;
    quietWorld(&w);
    w.balance = 3000;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(!w.connect(1, 0));
    // Dragging from the new station onto an end works as well as from the end.
    try std.testing.expect(w.connect(2, 1));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, w.services[0].line.?.stopSlice());
    try std.testing.expect(!w.canConnect(1, 2));

    // Growing at the front renumbers the stops but leaves the train where it was.
    w.disconnect();
    try std.testing.expect(w.connect(1, 2));
    run(&w, 3);
    const before = w.trainPose(0).?.pos;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, w.services[0].line.?.stopSlice());
    try std.testing.expect(samePoint(before, w.trainPose(0).?.pos));
    try std.testing.expect(!w.canConnect(1, 0));
    try std.testing.expect(!w.canConnect(1, 2));
}

fn samePoint(a: Vec2, b: Vec2) bool {
    return length(a - b) < 0.01;
}

test "the train stops at a middle station and only takes passengers going its way" {
    var w: World = undefined;
    quietWorld(&w);
    for ([_]Shape{ .triangle, .square }) |dest| w.stations[0].waiting.push(dest);
    for ([_]Shape{ .circle, .triangle }) |dest| w.stations[1].waiting.push(dest);
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(w.connect(1, 2));
    try std.testing.expect(w.addTrain());

    // The second train starts at Highmoor, so it reaches Millbank first, heading for Pine End:
    // it takes the circle passenger and leaves the triangle one for the train going the other way.
    try runUntil(&w, struct {
        fn done(v: *const World) bool {
            return v.services[0].trains[1].moving and v.services[0].trains[1].stop == 0;
        }
    }.done);
    try std.testing.expectEqualSlices(Shape, &.{.circle}, w.services[0].trains[1].riders.slice());
    try std.testing.expectEqualSlices(Shape, &.{.triangle}, w.stations[1].waiting.slice());

    // The first train drops the square passenger at Millbank and picks up the triangle one.
    try runUntil(&w, struct {
        fn done(v: *const World) bool {
            return v.services[0].trains[0].moving and v.services[0].trains[0].stop == 2;
        }
    }.done);
    const riders = w.services[0].trains[0].riders.slice();
    try std.testing.expectEqualSlices(Shape, &.{ .triangle, .triangle }, riders);
    try std.testing.expectEqual(0, w.stations[1].waiting.len);

    run(&w, 40);
    try std.testing.expectEqual(4, w.delivered);
    for (w.stationSlice()) |s| try std.testing.expectEqual(0, s.waiting.len);
    for (w.trainSlice()) |t| try std.testing.expectEqual(0, t.riders.len);
}

test "the player adds trains up to the limit, each starting in the biggest gap" {
    var w: World = undefined;
    quietWorld(&w);
    w.balance = 4000;
    try std.testing.expect(!w.addTrain());
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(w.connect(1, 2));
    try std.testing.expectEqual(1, w.trainSlice().len);

    // The first train waits at Pine End, so the second one starts at Highmoor facing back.
    try std.testing.expect(w.addTrain());
    try std.testing.expectEqual(-1, w.services[0].trains[1].dir);
    try std.testing.expect(length(w.trainPose(1).?.pos - w.stations[2].pos) <= platform_gap + 0.01);
    // With both ends taken, the third waits at Millbank heading out: it is 295 units around
    // the round trip from the nearest train, while Millbank heading back is only 87 behind
    // the Highmoor train.
    try std.testing.expect(w.addTrain());
    try std.testing.expectEqual(1, w.services[0].trains[2].stop);
    try std.testing.expectEqual(1, w.services[0].trains[2].dir);
    try std.testing.expect(!w.addTrain());
    try std.testing.expectEqual(max_trains, w.trainSlice().len);

    // Removing the line loses the riders of every train; a new line starts with one train.
    w.services[0].trains[0].riders.push(.square);
    w.services[0].trains[1].riders.push(.circle);
    w.disconnect();
    try std.testing.expectEqual(2, w.missed);
    try std.testing.expectEqual(null, w.trainPose(0));
    try std.testing.expect(w.connect(2, 1));
    try std.testing.expectEqual(1, w.trainSlice().len);
}

test "trains that start together spread out around the line" {
    var w: World = undefined;
    fixedWorld(&w);
    w.balance = 3000;
    try std.testing.expect(w.connect(0, 1));
    try std.testing.expect(w.connect(1, 2));
    try std.testing.expect(w.addTrain());
    try std.testing.expect(w.addTrain());
    const s = &w.services[0];
    s.trains[1] = s.trains[0];
    s.trains[2] = s.trains[0];
    // A train leaves an end only once the one ahead leads by its share of the round trip.
    // Covering that takes this long even at the peak of the eased motion, 1.5 times the average.
    const fair_lead = 2 * s.line.?.route.totalLength() * sim.headway_share / max_trains;
    const shortest = fair_lead / (1.5 * sim.train_speed);
    var leaving: [max_trains]bool = @splat(false);
    var last: ?f64 = null;
    var departures: usize = 0;
    while (w.elapsed < 300) {
        w.update(1.0 / 60.0);
        for (s.trainSlice(), &leaving) |t, *was| {
            const now = t.moving and t.dir > 0 and t.stop == 1;
            defer was.* = now;
            if (!now or was.*) continue;
            if (last) |at| try std.testing.expect(w.elapsed - at > shortest);
            last = w.elapsed;
            departures += 1;
        }
    }
    // Every train keeps making trips.
    try std.testing.expect(departures > 3 * max_trains);
}

fn runUntil(w: *World, comptime done: fn (*const World) bool) !void {
    var steps: usize = 0;
    while (!done(w)) : (steps += 1) {
        try std.testing.expect(steps < 60 * 60);
        w.update(1.0 / 60.0);
    }
}

test "station selection includes the radius but excludes points just outside" {
    var w: World = undefined;
    quietWorld(&w);
    const p = w.stations[1].pos + Vec2{ -3, 4 };
    try std.testing.expectEqual(@as(?usize, 1), w.stationAt(p, 5));
    try std.testing.expectEqual(null, w.stationAt(p, 4.99));
}

test "line selection measures distance to the diagonal and stops at the endpoints" {
    const r = Route.octilinear(.{ 0, 0 }, .{ 100, -40 });
    // The perpendicular from (53, -17) meets the diagonal at (50, -20).
    try std.testing.expectApproxEqAbs(3 * @sqrt(2.0), r.distanceTo(.{ 53, -17 }), 0.001);
    try std.testing.expectEqual(5, r.distanceTo(.{ -4, 3 }));
    try std.testing.expectEqual(5, r.distanceTo(.{ 103, -44 }));
}

test "boarding takes the oldest matching passenger and preserves the remaining queue" {
    var w: World = undefined;
    quietWorld(&w);
    const queue = &w.stations[0].waiting;
    for ([_]Shape{ .triangle, .square, .triangle, .square }) |dest| queue.push(dest);
    try std.testing.expect(w.connect(0, 1));
    w.update(board_interval / 2.0);
    try std.testing.expectEqual(0, w.services[0].trains[0].riders.len);
    w.update(board_interval / 2.0);
    try std.testing.expectEqualSlices(Shape, &.{.square}, w.services[0].trains[0].riders.slice());
    try std.testing.expectEqualSlices(Shape, &.{ .triangle, .triangle, .square }, queue.slice());
}

test "removing a reverse line counts only riders once and leaves the queue for the next train" {
    var w: World = undefined;
    quietWorld(&w);
    w.balance = 3000;
    w.stations[1].waiting.push(.circle);
    w.stations[1].waiting.push(.circle);
    try std.testing.expect(w.connect(1, 0));
    try std.testing.expectEqual(w.stations[1].pos - Vec2{ platform_gap, 0 }, w.trainPose(0).?.pos);
    w.update(board_interval);
    w.disconnect();
    w.disconnect();
    try std.testing.expectEqual(null, w.trainPose(0));
    try std.testing.expectEqual(1, w.missed);
    try std.testing.expectEqual(1, w.stations[1].waiting.len);

    try std.testing.expect(w.connect(0, 1));
    try std.testing.expectEqual(0, w.services[0].trains[0].riders.len);
    run(&w, 30);
    try std.testing.expectEqual(1, w.delivered);
    try std.testing.expectEqual(1, w.missed);
}

test "an hour of frames adds up to an hour at every common refresh rate" {
    // Steps a quiet world for one wall-clock hour at each rate. An f32 sum stalls as it grows:
    // at 144 frames per second it reached only 3579.136 seconds. The f64 sum must stay within
    // the rounding of the f32 step itself, under a millisecond over the hour.
    const rates = [_]u32{ 30, 60, 144, 165, 240 };
    for (rates) |rate| {
        errdefer std.debug.print("frames per second {d}\n", .{rate});
        var w: World = undefined;
        quietWorld(&w);
        const dt: f32 = 1.0 / @as(f32, @floatFromInt(rate));
        for (0..rate * 3600) |_| w.update(dt);
        try std.testing.expectApproxEqAbs(@as(f64, 3600), w.elapsed, 1e-3);
    }
}

test "a charge a day into the game ages by the frames that follow it" {
    // A day in, an f32 clock moves in steps of 1/128 second, so 144 Hz frames would age the
    // label by 0.28 seconds instead of 0.25. The charge time and the age must stay exact.
    var w: World = undefined;
    fixedWorld(&w);
    const start: f64 = 24 * 60 * 60 + 0.001;
    w.elapsed = start;
    try std.testing.expect(w.connect(0, 1));
    const charge = w.stations[1].transactions[0];
    try std.testing.expect(charge.amount < 0);
    try std.testing.expectEqual(start, charge.time);
    const dt: f32 = 1.0 / 144.0;
    for (0..36) |_| w.update(dt);
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), w.elapsed - charge.time, 1e-6);
}
