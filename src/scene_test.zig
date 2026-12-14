const std = @import("std");
const sim = @import("sim.zig");
const board = @import("board.zig");
const atlas = @import("atlas.zig");
const Layer = @import("Layer.zig");
const view = @import("scene.zig");
const Vec2 = sim.Vec2;
const Camera = view.Camera;
const Color = view.Color;
const Scene = view.Scene;
const Ui = view.Ui;
const Vertex = view.Vertex;
const overMap = view.overMap;
const board_size = view.board_size;
const top_bar = view.top_bar;
const bottom_bar = view.bottom_bar;
const map_center = view.map_center;
const amber = view.amber;
const mint = view.mint;

test "native text keeps case, kerns pairs and emits one quad per visible code point" {
    var quads: [6 * 8]Layer.Vertex = undefined;
    var layer: Layer = .{ .vertices = &quads, .data = atlas.embedded };
    var drawing: Scene = .{ .vertices = &.{}, .lettering = &layer };
    const a = drawing.textWidth("A", .{ .size = 14, .tracking = 0 });
    const v = drawing.textWidth("V", .{ .size = 14, .tracking = 0 });
    const pair = drawing.textWidth("AV", .{ .size = 14, .tracking = 0 });
    try std.testing.expect(pair < a + v);
    try std.testing.expectApproxEqAbs(pair * 2, drawing.textWidth("AV", .{
        .size = 28,
        .tracking = 0,
    }), 0.001);

    drawing.text("Aa éŠ?🚆", 50, 30, .{ .size = 14 });
    try std.testing.expectEqual(6 * 6, layer.len);
    try std.testing.expect(!std.meta.eql(quads[0].sample, quads[6].sample));
    try std.testing.expect(!std.meta.eql(quads[12].sample, quads[24].sample));
    try std.testing.expect(!std.meta.eql(quads[18].sample, quads[24].sample));
    try std.testing.expectEqual(quads[24].sample, quads[30].sample);
    drawing.text("A", 50, 30, .{ .size = 14, .@"align" = .right });
    try std.testing.expectApproxEqAbs(quads[0].pos[0] - a, quads[36].pos[0], 0.001);
    drawing.text("A", 50, 30, .{ .size = 14, .bold = true });
    try std.testing.expect(!std.meta.eql(quads[0].sample, quads[42].sample));
}

test "title buttons keep the press on its original control across resizes" {
    const ui = @import("ui.zig");
    var controls = ui.Ui{};
    var vertices: [8192]Vertex = undefined;
    const first = ui.Button{
        .label = "Play",
        .area = .{ .min = .{ -100, 300 }, .size = .{ 200, 60 } },
        .ink = view.background,
        .face = mint,
        .hover = amber,
    };
    var second = first;
    second.label = "More";
    second.area.min[1] = 400;
    // A 480x480 window fits the design at half size, with 60 pixels above it.
    const Step = struct { window: Vec2, pointer: Vec2, edge: ui.Edge, clicked: bool = false };
    for ([_]Step{
        .{ .window = board_size, .pointer = .{ 640, 310 }, .edge = .pressed },
        .{ .window = .{ 480, 480 }, .pointer = .{ 240, 270 }, .edge = .released },
        .{ .window = .{ 480, 480 }, .pointer = .{ 290, 210 }, .edge = .pressed },
        .{ .window = .{ 480, 480 }, .pointer = .{ 240, 210 }, .edge = .released },
        .{ .window = board_size, .pointer = .{ 640, 310 }, .edge = .pressed },
        .{ .window = .{ 480, 480 }, .pointer = .{ 190, 210 }, .edge = .released, .clicked = true },
    }) |step| {
        var drawing = Scene{ .vertices = &vertices };
        _ = controls.begin(&drawing, step.window, .{ 960, 720 }, step.pointer, step.edge);
        try std.testing.expectEqual(step.clicked, controls.button(&drawing, first));
        try std.testing.expect(!controls.button(&drawing, second));
    }
}

test "the title fits the frame budget at extreme aspect ratios" {
    // A 3840x36 window shows 76,800 design units across, and its viaduct alone once passed
    // the shared budget: Debug panicked and WebAssembly stopped at 524,286 vertices.
    const ui = @import("ui.zig");
    const title = @import("title.zig");
    const vertices = try std.testing.allocator.alloc(Vertex, board.vertex_count_max);
    defer std.testing.allocator.free(vertices);
    for ([_]Vec2{ .{ 3840, 36 }, .{ 7680, 1 }, .{ 1, 7680 } }) |window| {
        var controls = ui.Ui{};
        var drawing = Scene{ .vertices = vertices };
        const size = controls.begin(&drawing, window, title.design, .{ 0, 0 }, .none);
        try std.testing.expect(!title.draw(&drawing, &controls, size, 1));
        try std.testing.expectEqual(0, drawing.len % 3);
        try std.testing.expect(drawing.len <= board.vertex_count_max - board.vertex_count_max / 8);
    }
}

test "map picking excludes the bars and the far board edge" {
    try std.testing.expect(overMap(.{ 0, 56 }));
    try std.testing.expect(overMap(.{ 1279, 667 }));
    try std.testing.expect(!overMap(.{ -1, 300 }));
    try std.testing.expect(!overMap(.{ 1280, 300 }));
    try std.testing.expect(!overMap(.{ 640, 55 }));
    try std.testing.expect(!overMap(.{ 640, 668 }));
}

test "zooming all the way out from a corner fits the region between the bars" {
    var cam = Camera{};
    cam.update(1, .{ 100, 200 }, 0, .{ 5000, -5000 });
    cam.update(1, .{ 100, 200 }, -30, .{ 0, 0 });
    const first = cam.project(sim.world_min);
    const last = cam.project(sim.world_min + sim.world_size);
    try std.testing.expect(first[0] >= 0 and last[0] <= board_size[0]);
    try std.testing.expectApproxEqAbs(@as(f32, top_bar), first[1], 0.001);
    try std.testing.expectApproxEqAbs(board_size[1] - bottom_bar, last[1], 0.001);
}

test "zoom holds its focus while the pointer moves, then pan preserves picking" {
    var cam = Camera{};
    const focus: Vec2 = .{ 800, 250 };
    cam.update(0.01, focus, 5, .{ 0, 0 });
    try std.testing.expect(cam.zoom > 1 and cam.zoom < 2);
    cam.update(1, .{ 120, 300 }, 0, .{ 30, -20 });
    try std.testing.expect(sim.length(cam.project(focus) - Vec2{ 830, 230 }) < 0.001);
    try std.testing.expect(sim.length(cam.unproject(.{ 1190, 190 }) - Vec2{ 980, 230 }) < 0.001);
}

test "the footer switches from a shortfall to an affordable opening at the exact price" {
    var world: sim.World = undefined;
    world.init(42);
    const cost = world.connectionCost(0, 1);
    const vertices = try std.testing.allocator.alloc(Vertex, board.vertex_count_max);
    defer std.testing.allocator.free(vertices);
    var scene: Scene = .{ .vertices = vertices };
    const ui: Ui = .{
        .cursor = world.stations[1].pos,
        .hover = 1,
        .drag_from = 0,
        .paused = false,
        .rejected_cost = null,
    };
    var camera: Camera = .{};
    camera.update(1, map_center, -20, .{ 0, 0 });
    for ([_]u64{ cost - 1, cost }, [_]Color{ amber, mint }) |balance, expected| {
        world.balance = balance;
        scene.drawWorld(&world, ui, camera);
        var found = false;
        for (scene.items()) |v| {
            // Look only at the status message, clear of the train slots and controls.
            if (v.pos[0] < 232 or v.pos[0] > 800 or v.pos[1] < board_size[1] - bottom_bar) continue;
            const is_amber = std.mem.eql(f32, &v.color, &amber);
            const is_mint = std.mem.eql(f32, &v.color, &mint);
            if (!is_amber and !is_mint) continue;
            try std.testing.expectEqual(expected, v.color);
            found = true;
        }
        try std.testing.expect(found);
    }
}

test "a busy freight line fits the frame and draws later layers in front" {
    var world: sim.World = undefined;
    world.init(42);
    try std.testing.expect(world.connect(0, 3));
    try std.testing.expect(world.connect(3, 4));
    try std.testing.expect(world.connect(4, 1));
    world.industry = .{ .miners = 1, .workers = 1, .factory_ore = 1 };
    for (0..sim.station_capacity) |_| world.stations[0].waiting.push(.square);
    for (0..60) |_| world.update(1.0 / 60.0);

    const vertices = try std.testing.allocator.alloc(Vertex, board.vertex_count_max);
    defer std.testing.allocator.free(vertices);
    const Frame = @import("Frame.zig");
    const quads = try std.testing.allocator.alloc(Layer.Vertex, Layer.vertex_count_max);
    defer std.testing.allocator.free(quads);
    var layer: Layer = .{ .data = atlas.embedded, .vertices = quads };
    var input = Frame{
        .world = &world,
        .lettering = &layer,
        .camera = .{},
        .ui = .{
            .cursor = map_center,
            .hover = null,
            .drag_from = null,
            .paused = true,
            .rejected_cost = null,
        },
        .vertices = vertices,
    };
    const frame = vertices[0..Frame.draw(&input)];
    try std.testing.expectEqual(view.background, input.background);
    try std.testing.expect(frame.len > 0 and frame.len + 3 <= vertices.len);
    try std.testing.expectEqual(0, frame.len % 3);
    var depth: f32 = 1;
    for (frame) |v| {
        try std.testing.expect(std.math.isFinite(v.pos[0]) and std.math.isFinite(v.pos[1]));
        try std.testing.expect(v.pos[2] <= depth and v.pos[2] >= 0);
        depth = v.pos[2];
    }
    try std.testing.expect(depth < frame[0].pos[2]);
    try std.testing.expect(layer.len > 12);
    try std.testing.expectEqual(0, layer.len % 6);
    depth = 1;
    for (quads[0..layer.len]) |v| {
        try std.testing.expect(v.pos[2] <= depth and v.pos[2] >= 0);
        try std.testing.expect(v.sample[0] >= 0 and v.sample[0] < atlas.width);
        try std.testing.expect(v.sample[1] >= 0 and v.sample[1] < atlas.height);
        depth = v.pos[2];
    }
    // The last button's icon must be nearer than its flat face.
    try std.testing.expect(depth < frame[frame.len - 1].pos[2]);
}

test "riders changing trains at a mine or the factory appear on the map" {
    // Seed 42 links cities 0 and 1 through the hub, whose queue reached three riders after
    // 11.55 s at the mine and 17.10 s at the factory while the frame drew no trace of them.
    const vertices = try std.testing.allocator.alloc(Vertex, board.vertex_count_max);
    defer std.testing.allocator.free(vertices);
    for ([_]sim.Shape{ .mine, .factory }, [_]usize{ 3, 4 }) |shape, hub| {
        var world: sim.World = undefined;
        world.init(42);
        world.balance = 1_000_000;
        try std.testing.expectEqual(shape, world.stations[hub].shape);
        try std.testing.expect(world.connect(0, hub));
        world.selected = 1;
        try std.testing.expect(world.connect(hub, 1));
        for (0..60 * 20) |_| {
            if (world.stations[hub].waiting.len >= 3) break;
            world.update(1.0 / 60.0);
        }
        try std.testing.expectEqual(3, world.stations[hub].waiting.len);

        var scene: Scene = .{ .vertices = vertices };
        scene.drawWorld(&world, paused_ui, .{});
        const with_riders = scene.len;
        world.stations[hub].waiting.len = 0;
        scene = .{ .vertices = vertices };
        scene.drawWorld(&world, paused_ui, .{});
        try std.testing.expect(scene.len < with_riders);
    }
}

fn fitCamera() Camera {
    var camera: Camera = .{};
    camera.update(1, map_center, -30, .{ 0, 0 });
    std.debug.assert(camera.zoom == board.fit_zoom);
    return camera;
}

/// Draws one frame into exactly the shared budget. Safety builds panic when it overflows, and
/// other builds drop shapes so the count stops within one shape of the budget. Requiring an
/// eighth to stay unused catches that truncation and leaves room for heavier seeds.
fn expectFrameFits(vertices: []Vertex, world: *const sim.World, ui: Ui, camera: Camera) !void {
    std.debug.assert(vertices.len == board.vertex_count_max);
    var scene: Scene = .{ .vertices = vertices };
    scene.drawWorld(world, ui, camera);
    try std.testing.expect(scene.len > 0);
    try std.testing.expectEqual(0, scene.len % 3);
    try std.testing.expect(scene.len <= board.vertex_count_max - board.vertex_count_max / 8);
    const quads = try std.testing.allocator.alloc(Layer.Vertex, Layer.vertex_count_max);
    defer std.testing.allocator.free(quads);
    var layer: Layer = .{ .data = atlas.embedded, .vertices = quads };
    scene.lettering = &layer;
    scene.drawWorld(world, ui, camera);
    try std.testing.expect(layer.len <= quads.len - quads.len / 8);
}

const paused_ui: Ui = .{
    .cursor = map_center,
    .hover = null,
    .drag_from = null,
    .paused = true,
    .rejected_cost = null,
};

test "four paused rebuilds of every station fit the frame budget at fit zoom" {
    // Seed 0 drew 276,543 vertices here, past the old 1 << 18: Debug panicked and ReleaseSmall
    // dropped shapes. Time stands still, so every spending label stays on screen.
    var world: sim.World = undefined;
    world.init(0);
    world.balance = 1_000_000;
    for (0..4) |round| {
        if (round > 0) world.disconnect();
        for (0..sim.max_stations - 1) |i| try std.testing.expect(world.connect(i, i + 1));
    }
    // Opening the line charges its second stop and each extension the new one.
    for (world.stations[1..world.station_count]) |*st| {
        for (st.transactions) |transaction| {
            try std.testing.expect(transaction.amount < 0);
            try std.testing.expectEqual(world.elapsed, transaction.time);
        }
    }
    const vertices = try std.testing.allocator.alloc(Vertex, board.vertex_count_max);
    defer std.testing.allocator.free(vertices);
    const camera = fitCamera();
    try expectFrameFits(vertices, &world, paused_ui, camera);
    world.disconnect();
    try expectFrameFits(vertices, &world, paused_ui, camera);
}

test "full trains, queues and payments fit at fit zoom and beside every station" {
    // The largest charge is a train plus track across the whole region, since an octilinear
    // leg is never longer than its width plus its height. Earnings merge only within a
    // fraction of a second, far below it. So "-8888" is the widest label in the heaviest digit.
    const charge_max = @ceil((sim.world_size[0] + sim.world_size[1]) * sim.track_rate) +
        sim.train_price;
    comptime std.debug.assert(charge_max <= 8888);

    var world: sim.World = undefined;
    world.init(0);
    world.balance = 1_000_000;
    for (0..sim.max_stations - 2) |i| try std.testing.expect(world.connect(i, i + 1));
    world.selected = 1;
    try std.testing.expect(world.connect(sim.max_stations - 2, sim.max_stations - 1));
    for (0..sim.max_services) |index| {
        world.selected = index;
        for (1..sim.max_trains) |_| try std.testing.expect(world.addTrain());
        const service = &world.services[index];
        try std.testing.expectEqual(sim.max_trains, service.train_count);
        // Squares are the costliest rider and passenger shape.
        for (service.trains[0..service.train_count]) |*train| {
            while (!train.riders.full()) train.riders.push(.square);
        }
    }
    for (world.stationSlice()) |*st| {
        while (!st.waiting.full()) st.waiting.push(.square);
        for (&st.transactions) |*transaction| {
            transaction.* = .{ .amount = -8888, .time = world.elapsed };
        }
        // The header totals every city's goods in the same 32 bits.
        st.goods_received = std.math.maxInt(u32) / sim.max_stations;
        st.light.points = std.math.maxInt(u32);
    }
    world.industry = .{
        .miners = 1,
        .workers = 1,
        .factory_ore = 1,
        .mined = std.math.maxInt(u32),
        .made = std.math.maxInt(u32),
    };
    world.balance = std.math.maxInt(u64);
    world.delivered = std.math.maxInt(u32);
    world.missed = std.math.maxInt(u32);

    const vertices = try std.testing.allocator.alloc(Vertex, board.vertex_count_max);
    defer std.testing.allocator.free(vertices);
    var hover_ui = paused_ui;
    hover_ui.hover = 0;
    hover_ui.rejected_cost = std.math.maxInt(u64);
    var drag_ui = hover_ui;
    drag_ui.drag_from = 0;
    drag_ui.hover = sim.max_stations - 1;
    const fit = fitCamera();
    try expectFrameFits(vertices, &world, hover_ui, fit);
    try expectFrameFits(vertices, &world, drag_ui, fit);
    // From 0.75 up, stations draw their boards and queues, but only those near the screen.
    for (world.stationSlice()) |*st| {
        var camera: Camera = .{ .zoom = 0.75, .target = 0.75 };
        camera.offset = map_center - st.pos * sim.splat(camera.zoom);
        camera.update(0, map_center, 0, .{ 0, 0 });
        try expectFrameFits(vertices, &world, hover_ui, camera);
    }
}

test "the service clock and station pulse keep their precision in long games" {
    // The clock opens at 17:42 and wraps after midnight.
    try std.testing.expectEqual(17 * 60 + 42, view.clockMinutes(0));
    try std.testing.expectEqual(18 * 60, view.clockMinutes(10));
    try std.testing.expectEqual(5 * 60 + 42, view.clockMinutes(400));
    // 25000001.5 clock minutes in: an f32 cannot hold this time to the second, and its
    // integer conversion overflowed u32 for long games. 25000001 % 1440 = 161, so 20:23.
    try std.testing.expectEqual(20 * 60 + 23, view.clockMinutes(25_000_001.5 / 1.8));
    try std.testing.expect(view.clockMinutes(1e10) < 24 * 60);
    // 1e8 seconds in, f32 time moves in steps of 8 seconds; half a second must still turn
    // the pulse by 0.3, and the next station stays half a cycle ahead.
    const long: f64 = 1e8;
    try std.testing.expectApproxEqAbs(@as(f32, 0), view.pulsePhase(long, 0), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), view.pulsePhase(long + 0.5, 0), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), view.pulsePhase(long + 0.5, 1), 1e-6);
}
