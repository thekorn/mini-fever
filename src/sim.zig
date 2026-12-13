//! Game simulation: stations, the line the player builds, the train on it, and passengers.
//! It has no rendering or platform dependencies, so it runs in plain unit tests.
const std = @import("std");
const economy = @import("economy.zig");
const geography = @import("terrain.zig");
const lighting = @import("light.zig");
const freight = @import("freight.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const transfers = @import("transfer.zig");

pub const starting_budget = 2000;
pub const track_rate = 1.0;
pub const train_price = 500;
pub const fare = 25;
pub const goods_price = 100;

pub const Vec2 = @Vector(2, f32);

pub fn length(v: Vec2) f32 {
    return @sqrt(@reduce(.Add, v * v));
}

pub fn splat(x: f32) Vec2 {
    return @splat(x);
}

/// Stations come in shapes; a passenger is the shape of the station it wants to reach.
pub const Shape = enum {
    circle,
    square,
    triangle,
    mine,
    factory,

    pub fn city(shape: Shape) bool {
        return shape != .mine and shape != .factory;
    }
};

/// The original district stays at the center of the region.
pub const world_size: Vec2 = .{ 3840, 2160 };
pub const world_min: Vec2 = .{ -1280, -720 };

pub const station_capacity = 12;
pub const train_capacity = 6;
/// Average train speed in world units per second.
pub const train_speed = 150.0;
/// Extra seconds per trip spent speeding up and slowing down.
pub const ramp_time = 0.6;
/// Seconds for one passenger to get on or off.
pub const board_interval = 0.3;
/// Shortest stop at a station, even when nobody boards.
pub const min_dwell = 0.8;
/// Trains stop this far along the line from a station's center, so the station stays visible.
pub const platform_gap = 52.0;
pub const max_stations = 14;
/// Most trains the player can run on one line.
pub const max_trains = 3;
/// Lines the player can open.
pub const max_services = 2;
/// Share of an even spacing a train waits for at the end of the line before leaving.
pub const headway_share = 0.85;

/// A fixed-capacity queue of passengers in arrival order.
pub fn Passengers(comptime capacity: usize) type {
    return struct {
        items: [capacity]Shape = undefined,
        len: usize = 0,

        const Self = @This();

        pub fn slice(self: *const Self) []const Shape {
            return self.items[0..self.len];
        }

        pub fn full(self: *const Self) bool {
            return self.len == capacity;
        }

        pub fn push(self: *Self, dest: Shape) void {
            std.debug.assert(!self.full());
            self.items[self.len] = dest;
            self.len += 1;
        }

        /// Removes the passenger who has waited longest for `dest`, if any.
        pub fn take(self: *Self, dest: Shape) bool {
            return self.takeAny(.initOne(dest)) != null;
        }

        /// Removes and returns the passenger who has waited longest for any of `shapes`.
        pub fn takeAny(self: *Self, shapes: std.EnumSet(Shape)) ?Shape {
            for (self.slice(), 0..) |s, i| {
                if (!shapes.contains(s)) continue;
                std.mem.copyForwards(Shape, self.items[i .. self.len - 1], self.items[i + 1 .. self.len]);
                self.len -= 1;
                return s;
            }
            return null;
        }
    };
}

const Transaction = struct { amount: i64 = 0, time: f32 = 0 };

pub const Station = struct {
    pos: Vec2,
    shape: Shape,
    regional: bool = false,
    goods_received: u32 = 0,
    /// Grows as riders and crates arrive here.
    light: lighting.Light = .{},
    transactions: [4]Transaction = @splat(.{}),
    waiting: Passengers(station_capacity) = .{},
    /// Seconds until the next passenger appears here.
    spawn_timer: f32,
};

/// A track path drawn in the schematic style: only horizontal, vertical, and 45 degree segments.
pub const Route = struct {
    // An octilinear connection adds at most three points per station.
    points: [1 + 3 * (max_stations - 1)]Vec2 = undefined,
    len: usize = 0,

    /// Goes straight, turns 45 degrees for the diagonal part, and goes straight again,
    /// splitting the straight distance evenly between both ends.
    pub fn octilinear(a: Vec2, b: Vec2) Route {
        const d = b - a;
        const diag_len = @min(@abs(d[0]), @abs(d[1]));
        const diag = Vec2{ std.math.sign(d[0]), std.math.sign(d[1]) } * splat(diag_len);
        const half_straight = (d - diag) * splat(0.5);
        var r: Route = .{};
        r.add(a);
        if (diag_len > 0.01) {
            r.add(a + half_straight);
            r.add(a + half_straight + diag);
        }
        r.add(b);
        return r;
    }

    fn add(r: *Route, p: Vec2) void {
        if (r.len > 0 and length(p - r.points[r.len - 1]) < 0.01) return;
        r.points[r.len] = p;
        r.len += 1;
    }

    pub fn slice(r: *const Route) []const Vec2 {
        return r.points[0..r.len];
    }

    pub fn totalLength(r: *const Route) f32 {
        var total: f32 = 0;
        for (1..r.len) |i| total += length(r.points[i] - r.points[i - 1]);
        return total;
    }

    pub const Sample = struct { pos: Vec2, dir: Vec2 };

    /// Position and unit direction of travel at `dist` from the first point.
    pub fn sample(r: *const Route, dist: f32) Sample {
        var left = @max(dist, 0);
        var dir: Vec2 = .{ 1, 0 };
        for (1..r.len) |i| {
            const segment = r.points[i] - r.points[i - 1];
            const segment_len = length(segment);
            dir = segment / splat(segment_len);
            if (left <= segment_len) return .{ .pos = r.points[i - 1] + dir * splat(left), .dir = dir };
            left -= segment_len;
        }
        return .{ .pos = r.points[r.len - 1], .dir = dir };
    }

    /// Shortest distance from `p` to the path.
    pub fn distanceTo(r: *const Route, p: Vec2) f32 {
        var best: f32 = length(p - r.points[0]);
        for (1..r.len) |i| {
            const a = r.points[i - 1];
            const ab = r.points[i] - a;
            const t = std.math.clamp(@reduce(.Add, (p - a) * ab) / @reduce(.Add, ab * ab), 0, 1);
            best = @min(best, length(p - (a + ab * splat(t))));
        }
        return best;
    }
};

/// A line through stations in order. The route starts at `stops[0]` and passes each stop.
pub const Line = struct {
    stops: [max_stations]usize = undefined,
    len: usize = 0,
    route: Route = .{},
    /// Distance along the route of each stop.
    stop_dist: [max_stations]f32 = undefined,

    pub fn stopSlice(l: *const Line) []const usize {
        return l.stops[0..l.len];
    }

    pub fn has(l: *const Line, station: usize) bool {
        return std.mem.findScalar(usize, l.stopSlice(), station) != null;
    }

    /// Whether `station` is the first or last stop, where the line can grow.
    pub fn isEnd(l: *const Line, station: usize) bool {
        return station == l.stops[0] or station == l.stops[l.len - 1];
    }

    pub fn rebuild(l: *Line, stations: []const Station) void {
        l.route = .{};
        l.route.add(stations[l.stops[0]].pos);
        l.stop_dist[0] = 0;
        for (1..l.len) |i| {
            const leg = Route.octilinear(stations[l.stops[i - 1]].pos, stations[l.stops[i]].pos);
            for (leg.slice()[1..]) |p| l.route.add(p);
            l.stop_dist[i] = l.route.totalLength();
        }
    }

    /// Where a train arriving at stop `i` while moving in `dir` halts: short of the station,
    /// but never more than halfway back along the leg it came on.
    pub fn platform(l: *const Line, i: usize, dir: i8) f32 {
        const prev = @as(isize, @intCast(i)) - dir;
        const leg = if (prev >= 0 and prev < l.len) @abs(l.stop_dist[i] - l.stop_dist[@intCast(prev)]) else 0;
        return l.stop_dist[i] - @as(f32, @floatFromInt(dir)) * @min(platform_gap, leg / 2);
    }
};

pub const Train = struct {
    riders: Passengers(train_capacity) = .{},
    wagon: economy.Wagon = .empty,
    /// Index into the line's stops of the stop the train stands at, or is heading to.
    stop: usize = 0,
    /// +1 toward the last stop, -1 toward the first. While stopped, the way it leaves next.
    dir: i8 = 1,
    moving: bool = false,
    /// Seconds spent in the current stop or trip.
    timer: f32 = 0,
    /// Seconds collected toward the next passenger getting on or off.
    board_timer: f32 = 0,
    /// Distance along the route from the first stop.
    dist: f32 = 0,
    /// Distance along the route where the current trip started.
    from: f32 = 0,
    /// The load whose shift this train is holding for, while stopped.
    holding_for: ?economy.Load = null,
    /// Its running cost, and whether it waits at an end for the balance to cover it.
    cost: operating.Cost = .{},
};

/// One line and the trains that run on it.
pub const Service = struct {
    line: ?Line = null,
    trains: [max_trains]Train = undefined,
    train_count: usize = 0,
    /// Whether trains hold for a shift in progress. Survives removing the line.
    freight: freight.Policy = .wait,

    pub fn trainSlice(s: *const Service) []const Train {
        return s.trains[0..s.train_count];
    }
};

pub const World = struct {
    seed: u64,
    terrain: geography.Terrain,
    stations: [max_stations]Station = undefined,
    station_count: usize = 0,
    services: [max_services]Service = @splat(.{}),
    /// The service the player's line and train controls act on.
    selected: usize = 0,
    rng: std.Random.DefaultPrng,
    industry: economy.Economy = .{},
    balance: u64 = starting_budget,
    delivered: u32 = 0,
    /// Passengers who gave up because their station was full or their train was removed.
    missed: u32 = 0,
    elapsed: f32 = 0,

    pub fn init(seed: u64) World {
        var generator = std.Random.DefaultPrng.init(seed);
        const random = generator.random();
        while (true) {
            var w: World = .{ .seed = seed, .terrain = .generate(random), .rng = .init(seed) };
            // Try different starting points before discarding a region with a tight shoreline.
            for (0..6) |_| if (w.placeStations(random)) return w;
        }
    }

    fn placeStations(w: *World, random: std.Random) bool {
        const shapes = [max_stations]Shape{ .circle, .square, .triangle, .mine, .factory, .square, .triangle, .circle, .square, .circle, .triangle, .square, .triangle, .circle };
        // Grow the suggested freight line first, keeping each of its three legs within 400 units.
        const order = [max_stations]usize{ 0, 3, 4, 1, 2, 5, 6, 7, 8, 9, 10, 11, 12, 13 };
        for (order, 0..) |index, n| {
            const regional = n >= 5;
            const inset: f32 = if (shapes[index] == .factory) 190 else 125;
            const lo: Vec2 = if (regional) world_min + splat(200) else .{ inset, 185 };
            const hi: Vec2 = if (regional) world_min + world_size - splat(200) else .{ 1280 - inset, 580 };
            var best: f32 = if (regional) 380 else 260;
            var chosen: ?Vec2 = null;
            candidate: for (0..100) |_| {
                const p = geography.point(random, lo, hi);
                if (regional and p[0] > -100 and p[0] < 1380 and p[1] > -50 and p[1] < 780) continue;
                // Leave the upper right clear for the developer panel at both camera presets.
                if (regional) {
                    if (p[0] > 1780 and p[1] < -160) continue;
                } else if (p[0] + inset > 1020 and p[1] < 315) continue;
                if (n > 0 and n < 4 and Route.octilinear(w.stations[order[n - 1]].pos, p).totalLength() > 400) continue;
                var nearest = std.math.inf(f32);
                for (order[0..n]) |i| {
                    const gap = @abs(w.stations[i].pos - p);
                    // Workplaces have wide production boards above their stops.
                    if (!regional and gap[0] < 310 and gap[1] < 195) continue :candidate;
                    nearest = @min(nearest, length(gap));
                }
                if (nearest < best or !w.terrain.onLand(p, 90)) continue;
                chosen = p;
                if (!regional) break;
                // Spread outlying cities across the remaining dry land.
                best = nearest;
            }
            w.stations[index] = .{
                .pos = chosen orelse return false,
                .shape = shapes[index],
                .regional = regional,
                .spawn_timer = 0.8 + w.rng.random().float(f32) * 1.5,
            };
        }
        w.station_count = shapes.len;
        return true;
    }

    pub fn stationSlice(w: *World) []Station {
        return w.stations[0..w.station_count];
    }

    /// Index of the station within `radius` of `p`, if any.
    pub fn stationAt(w: *World, p: Vec2, radius: f32) ?usize {
        for (w.stationSlice(), 0..) |s, i| {
            if (length(s.pos - p) <= radius) return i;
        }
        return null;
    }

    /// Whether dragging between `a` and `b` builds track on the selected service: it opens
    /// a line, or extends its line from an end to a station not on it. Two open lines always
    /// share exactly one station.
    pub fn canConnect(w: *const World, a: usize, b: usize) bool {
        return network.canConnect(w, a, b);
    }

    pub fn addBudget(w: *World) void {
        w.balance += 1000;
    }

    pub fn trackCost(w: *const World, a: usize, b: usize) u64 {
        const leg = Route.octilinear(w.stations[a].pos, w.stations[b].pos);
        return @intFromFloat(@ceil(leg.totalLength() * track_rate));
    }

    pub fn connectionCost(w: *const World, a: usize, b: usize) u64 {
        const track = w.trackCost(a, b);
        return if (w.services[w.selected].line == null) track + train_price else track;
    }

    /// Opens the selected service's line from `a` to `b` with a train at `a`, or extends
    /// the line from one of its ends to a new station.
    pub fn connect(w: *World, a: usize, b: usize) bool {
        if (!w.canConnect(a, b)) return false;
        const cost = w.connectionCost(a, b);
        if (w.balance < cost) return false;
        const stations = w.stations[0..w.station_count];
        const s = &w.services[w.selected];
        if (s.line == null) {
            w.spend(b, cost);
            var line: Line = .{ .len = 2 };
            line.stops[0] = a;
            line.stops[1] = b;
            line.rebuild(stations);
            s.line = line;
            // As if it had arrived from the far end and turned around.
            s.trains[0] = .{ .dist = line.platform(0, -1) };
            s.train_count = 1;
            return true;
        }

        const line = &s.line.?;
        const end = if (line.has(a)) a else b;
        const new = if (end == a) b else a;
        w.spend(new, cost);
        const old_len = line.route.totalLength();
        if (end == line.stops[line.len - 1]) {
            line.stops[line.len] = new;
            line.len += 1;
            line.rebuild(stations);
        } else {
            std.mem.copyBackwards(usize, line.stops[1 .. line.len + 1], line.stops[0..line.len]);
            line.stops[0] = new;
            line.len += 1;
            line.rebuild(stations);
            // The route now starts further back, so each train's place along it moves too.
            const shift = line.route.totalLength() - old_len;
            for (s.trains[0..s.train_count]) |*t| {
                t.stop += 1;
                t.dist += shift;
                t.from += shift;
            }
        }
        return true;
    }

    /// Removes the selected service's line; passengers on board are lost.
    pub fn disconnect(w: *World) void {
        const s = &w.services[w.selected];
        if (s.line == null) return;
        for (s.trainSlice()) |t| w.missed += @intCast(t.riders.len);
        s.train_count = 0;
        s.line = null;
    }

    /// Adds a train to the selected line, up to `max_trains`. It waits at whichever platform,
    /// in whichever direction, is furthest around the round trip from the trains already running.
    pub fn addTrain(w: *World) bool {
        const s = &w.services[w.selected];
        const line = &(s.line orelse return false);
        if (s.train_count == max_trains or w.balance < train_price) return false;
        const round_trip = 2 * line.route.totalLength();
        var best: Train = .{};
        var best_gap: f32 = -1;
        for (0..line.len) |i| for ([_]i8{ 1, -1 }) |dir| {
            // A train leaves an end only away from it.
            if ((i == 0 and dir < 0) or (i == line.len - 1 and dir > 0)) continue;
            // It stands where a train coming the other way into an end, or the same way
            // through a middle stop, would have halted.
            const came = if (i == 0 or i == line.len - 1) -dir else dir;
            const c: Train = .{ .stop = i, .dir = dir, .dist = line.platform(i, came) };
            var gap = round_trip;
            for (s.trainSlice()) |*t| {
                const d = @abs(cyclePosition(line, &c) - cyclePosition(line, t));
                gap = @min(gap, @min(d, round_trip - d));
            }
            if (gap > best_gap) {
                best = c;
                best_gap = gap;
            }
        };
        w.spend(line.stops[best.stop], train_price);
        s.trains[s.train_count] = best;
        s.train_count += 1;
        return true;
    }

    /// Trains on the selected service.
    pub fn trainSlice(w: *const World) []const Train {
        return w.services[w.selected].trainSlice();
    }

    pub fn trainPose(w: *const World, i: usize) ?Route.Sample {
        const s = &w.services[w.selected];
        const line = s.line orelse return null;
        if (i >= s.train_count) return null;
        return line.route.sample(s.trains[i].dist);
    }

    pub fn update(w: *World, dt: f32) void {
        w.elapsed += dt;
        w.industry.update(dt);
        for (0..w.station_count) |i| {
            const s = &w.stations[i];
            if (!s.shape.city()) continue;
            // A town sends riders only while a line serves it, and dims while none does.
            const connected = w.served(i);
            s.light.updateConnection(connected, dt);
            if (!connected) continue;
            s.spawn_timer -= dt;
            if (s.spawn_timer <= 0) {
                w.spawn(i);
                s.spawn_timer += s.light.spawnDelay(w.rng.random().float(f32));
            }
        }
        for (&w.services, 0..) |*service, index| {
            if (service.line == null) continue;
            for (0..service.train_count) |i| w.updateTrain(index, i, dt);
        }
    }

    /// Whether a line stops at `station`.
    pub fn served(w: *const World, station: usize) bool {
        for (&w.services) |*service| {
            if (service.line) |*line| if (line.has(station)) return true;
        }
        return false;
    }

    /// Town shapes a rider starting at `station` can reach by train, changing lines if needed.
    pub fn reach(w: *const World, station: usize) std.EnumSet(Shape) {
        return network.reach(w, station);
    }

    /// A new rider wants one of the towns they can reach, each shape equally often.
    fn spawn(w: *World, i: usize) void {
        const s = &w.stations[i];
        const reachable = w.reach(i);
        const n = reachable.count();
        if (n == 0) return;
        if (s.waiting.full()) {
            w.missed += 1;
            s.light.turnAway();
            // A rider whose town the line no longer reaches gives up their place first.
            if (s.waiting.takeAny(reachable.complement()) == null) return;
        }
        var pick = w.rng.random().uintLessThan(usize, n);
        var shapes = reachable.iterator();
        while (shapes.next()) |shape| : (pick -= 1) {
            if (pick > 0) continue;
            s.waiting.push(shape);
            return;
        }
    }

    /// How far a train is around the line's round trip: out along the route, then back.
    pub fn cyclePosition(line: *const Line, t: *const Train) f32 {
        const len = line.route.totalLength();
        return if (t.dir > 0) t.dist else 2 * len - t.dist;
    }

    /// At either end of the line, a train waits until the train ahead of it on the round trip
    /// has a fair share of the trip's lead, so trains spread out instead of bunching.
    fn holdsForHeadway(s: *const Service, own: usize) bool {
        const line = &s.line.?;
        const t = &s.trains[own];
        if (t.stop != 0 and t.stop != line.len - 1) return false;
        const round_trip = 2 * line.route.totalLength();
        const fair_lead = round_trip * headway_share / @as(f32, @floatFromInt(s.train_count));
        for (s.trainSlice(), 0..) |*other, i| {
            if (i == own) continue;
            // A train waiting for its running cost holds nobody else up.
            if (other.cost.parked()) continue;
            const lead = @mod(cyclePosition(line, other) - cyclePosition(line, t), round_trip);
            // Two trains in exactly the same place: only the later one waits.
            if (lead == 0 and i > own) continue;
            if (lead < fair_lead) return true;
        }
        return false;
    }

    /// Shapes of the stops after stop `i` in direction `dir`.
    fn shapesAhead(w: *const World, line: *const Line, i: usize, dir: i8) std.EnumSet(Shape) {
        var set: std.EnumSet(Shape) = .empty;
        var k = @as(isize, @intCast(i)) + dir;
        while (k >= 0 and k < line.len) : (k += dir) set.insert(w.stations[line.stops[@intCast(k)]].shape);
        return set;
    }

    pub fn spend(w: *World, station: usize, cost: u64) void {
        w.balance -= cost;
        w.record(&w.stations[station], -@as(i64, @intCast(cost)));
    }

    fn earn(w: *World, here: *Station, amount: u64) void {
        w.balance += amount;
        w.record(here, @intCast(amount));
    }

    fn record(w: *const World, here: *Station, amount: i64) void {
        // Combine nearly simultaneous arrivals from different trains into one label.
        const recent = &here.transactions;
        if (amount > 0 and recent[0].amount > 0 and w.elapsed - recent[0].time < board_interval * 0.75) {
            recent[0].amount += amount;
        } else {
            std.mem.copyBackwards(Transaction, recent[1..], recent[0 .. recent.len - 1]);
            recent[0] = .{ .amount = amount, .time = w.elapsed };
        }
    }

    fn transfer(w: *World, t: *Train, here: *Station, ahead: std.EnumSet(Shape), policy: freight.Policy) bool {
        const city_ahead = ahead.contains(.circle) or ahead.contains(.square) or ahead.contains(.triangle);
        // Unload before loading so this train can take the output of its own delivery.
        for (std.enums.values(economy.Load)) |load| {
            const accepts = switch (load) {
                .miner => here.shape == .mine,
                .maker, .ore => here.shape == .factory,
                .goods => here.shape.city(),
            };
            if (!accepts or !t.wagon.contains(load)) continue;
            t.wagon.remove(load);
            if (load == .goods) {
                here.goods_received += 1;
                here.light.receiveCrate();
                w.earn(here, goods_price);
            } else {
                w.industry.receive(load);
                if (load == .miner or load == .maker) w.earn(here, fare);
            }
            return true;
        }
        for (std.enums.values(economy.Load)) |load| {
            const ships = switch (load) {
                .miner => here.shape.city() and ahead.contains(.mine),
                .maker => here.shape.city() and ahead.contains(.factory),
                .ore => here.shape == .mine and ahead.contains(.factory),
                .goods => here.shape == .factory and city_ahead,
            };
            if (!ships or t.wagon.contains(load)) continue;
            var incoming: usize = 0;
            for (&w.services) |*service| {
                for (service.trainSlice()) |other| incoming += @intFromBool(other.wagon.contains(load));
            }
            // Hold for an active shift only if this train can take its output onward.
            if (policy.shouldWait(&w.industry, load, incoming)) {
                t.holding_for = load;
                return true;
            }
            if (!w.industry.dispatch(load, incoming)) continue;
            t.wagon.insert(load);
            return true;
        }
        return false;
    }

    fn updateTrain(w: *World, index: usize, own: usize, dt: f32) void {
        const s = &w.services[index];
        const line = &s.line.?;
        const t = &s.trains[own];
        t.timer += dt;
        t.cost.tick(dt, &w.balance);
        if (t.moving) {
            const target = line.platform(t.stop, t.dir);
            const duration = @abs(target - t.from) / train_speed + ramp_time;
            const f = std.math.clamp(t.timer / duration, 0, 1);
            const eased = f * f * (3 - 2 * f);
            t.dist = t.from + (target - t.from) * eased;
            if (f >= 1) {
                t.moving = false;
                t.timer = 0;
                t.board_timer = 0;
                // At an end of the line the train turns around.
                if (t.stop == line.len - 1) t.dir = -1;
                if (t.stop == 0) t.dir = 1;
            }
            return;
        }

        // Stopped at a station: one passenger gets off or on per board_interval. Only
        // passengers bound for a stop further along this direction get on, or for a town
        // on the other line when the shared station lies ahead.
        const here = &w.stations[line.stops[t.stop]];
        const ahead = w.shapesAhead(line, t.stop, t.dir);
        const plan = transfers.Plan.init(w.stationSlice(), line, w.services[1 - index].line, t, ahead);
        t.board_timer += dt;
        var done = false;
        while (!done and t.board_timer >= board_interval) {
            t.board_timer -= board_interval;
            t.holding_for = null;
            if (t.riders.take(here.shape)) {
                w.delivered += 1;
                here.light.arrive();
                w.earn(here, fare);
            } else if (plan.change(t, here)) {
                // Changing lines: the rider waits here for the other line's train.
                continue;
            } else if (t.riders.takeAny(w.reach(line.stops[t.stop]).complement().differenceWith(.initOne(here.shape))) != null) {
                // Their town left the line while they rode, so they get off and give up.
                w.missed += 1;
            } else if (w.transfer(t, here, ahead, s.freight)) {
                continue;
            } else if (t.riders.full()) {
                done = true;
            } else if (here.waiting.takeAny(plan.board)) |dest| {
                t.riders.push(dest);
            } else {
                done = true;
            }
        }
        // A train the balance cannot pay for stays at an end of the line until it can.
        if (done and t.timer >= min_dwell and t.cost.canDepart(t.stop, line.len) and !holdsForHeadway(s, own)) {
            t.moving = true;
            t.from = t.dist;
            t.stop = @intCast(@as(isize, @intCast(t.stop)) + t.dir);
            t.timer = 0;
        }
    }
};
