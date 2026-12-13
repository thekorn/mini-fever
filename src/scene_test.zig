const std = @import("std");
const sim = @import("sim.zig");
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
    var world = sim.World.init(42);
    const cost = world.connectionCost(0, 1);
    const vertices = try std.testing.allocator.alloc(Vertex, 1 << 18);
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
    var world = sim.World.init(42);
    try std.testing.expect(world.connect(0, 3));
    try std.testing.expect(world.connect(3, 4));
    try std.testing.expect(world.connect(4, 1));
    world.industry = .{ .miners = 1, .workers = 1, .factory_ore = 1 };
    for (0..sim.station_capacity) |_| world.stations[0].waiting.push(.square);
    for (0..60) |_| world.update(1.0 / 60.0);

    const vertices = try std.testing.allocator.alloc(Vertex, 1 << 18);
    defer std.testing.allocator.free(vertices);
    const drawing = @import("frame.zig");
    var input = drawing.Frame{
        .world = &world,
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
    const frame = vertices[0..drawing.draw(&input)];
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
}
