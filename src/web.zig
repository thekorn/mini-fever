//! Event-driven browser host for the same simulation and triangle stream as Vulkan.
//! The export names are the API that web/game.js calls.
const std = @import("std");
const assert = std.debug.assert;
const sim = @import("sim.zig");
const scene = @import("scene.zig");
const board = @import("board.zig");
const endpoint = @import("endpoint.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const title = @import("title.zig");
const controls = @import("ui.zig");
const FixedStep = @import("FixedStep.zig");
const Music = @import("Music.zig");
const Player = @import("Player.zig");

var player: Player = .{};

/// Web Audio loops the complete stereo score independently of the board's frame rate.
export fn composeMusic() [*]const Player.Frame {
    player.compose();
    return &player.score;
}

export fn musicFrames() usize {
    return player.score.len;
}

export fn musicRate() u32 {
    return Player.rate;
}

export fn musicGain() f32 {
    const music: Music = .{};
    return @as(f32, @floatFromInt(music.gain())) / 100;
}

/// How long a rejected purchase stays on screen, unless the balance covers it sooner.
const notice_duration_s = 3;

var vertices: [board.vertex_count_max]scene.Vertex = undefined;
var world: sim.World = undefined;
var fixed_step: FixedStep = .{};
var camera: scene.Camera = .{};
var overlay: scene.Ui = .{
    .cursor = .{ 0, 0 },
    .hover = null,
    .drag_from = null,
    .paused = false,
    .rejected_cost = null,
};
/// The pointer in board coordinates, off the board until the first move.
var pointer: sim.Vec2 = .{ -1, -1 };
var pointer_radius: f32 = 16;
var panning = false;
var notice_left_s: f32 = 0;

var title_ui = controls.Ui{};
var title_window: sim.Vec2 = undefined;
var title_layout: [6]f32 = undefined;

/// Return the scene dimensions and the accessible button's bounds in CSS pixels.
export fn titleLayout(width: f32, height: f32) [*]const f32 {
    var drawing = scene.Scene{ .vertices = &vertices };
    title_window = .{ width, height };
    const size = title_ui.begin(&drawing, title_window, title.design, pointer, .none);
    const scale = title_window / size;
    const origin = (title.start_area.min + drawing.camera.offset) * scale;
    const extent = title.start_area.size * scale;
    title_layout = .{ size[0], size[1], origin[0], origin[1], extent[0], extent[1] };
    return &title_layout;
}

/// A zero count hands the canvas to the board after a successful release.
export fn titleFrame(time: f32, x: f32, y: f32, press_edge: bool, release_edge: bool) usize {
    var drawing = scene.Scene{ .vertices = &vertices };
    const edge: controls.Edge = if (press_edge)
        .pressed
    else if (release_edge)
        .released
    else
        .none;
    const size = title_ui.begin(&drawing, title_window, title.design, .{ x, y }, edge);
    if (title.draw(&drawing, &title_ui, size, time)) return 0;
    return drawing.len;
}

/// Starts the first game and every restart. Like the native R, a restart keeps the pause.
export fn start(seed: u32, touch: bool) void {
    world.init(seed);
    overlay.touch_hints = touch;
    fixed_step = .{};
    camera = .{};
    cancel();
    overlay.rejected_cost = null;
}

/// Finds the board point and station under the pointer after a camera change.
fn pick() void {
    overlay.cursor = camera.unproject(pointer);
    const pick_radius = @max(board.pick_radius, pointer_radius / camera.zoom);
    overlay.hover = if (scene.overMap(pointer))
        world.stationAt(overlay.cursor, pick_radius)
    else
        null;
}

export fn move(x: f32, y: f32, radius: f32) void {
    const previous = pointer;
    pointer = .{ x, y };
    pointer_radius = radius;
    if (panning) camera.update(0, pointer, 0, pointer - previous);
    pick();
}

export fn press(button: u32, shift: bool) void {
    if (!scene.overMap(pointer)) return;
    switch (button) {
        0 => if (overlay.hover) |station| {
            overlay.drag_from = station;
            const service = &world.services[world.selected];
            overlay.move_end = shift and endpoint.anchor(service, station) != null;
        } else {
            panning = true;
        },
        1 => panning = true,
        2 => if (network.lineAt(&world, overlay.cursor, 24)) |index| {
            world.selected = index;
            disconnect();
        },
        else => {},
    }
}

export fn cancel() void {
    panning = false;
    overlay.drag_from = null;
    overlay.move_end = false;
}

export fn release() void {
    defer cancel();
    const from = overlay.drag_from orelse return;
    const to = overlay.hover orelse return;
    const service = &world.services[world.selected];
    if (overlay.move_end) {
        const cost = endpoint.cost(&world, service, from, to) orelse return;
        const moved = endpoint.move(&world, service, from, to);
        overlay.rejected_cost = if (moved) null else cost;
    } else if (!world.connect(from, to) and world.canConnect(from, to)) {
        overlay.rejected_cost = world.connectionCost(from, to);
    } else {
        overlay.rejected_cost = null;
    }
    notice_left_s = notice_duration_s;
}

export fn zoom(scroll_steps: f32) void {
    if (scene.overMap(pointer)) camera.update(0, pointer, scroll_steps, sim.splat(0));
}

export fn fit() void {
    camera.target = board.fit_zoom;
    camera.anchor = scene.map_center;
}

export fn pause() void {
    overlay.paused = !overlay.paused;
}

/// Removes the selected line and drops a drag on it, so the release builds nothing.
export fn disconnect() void {
    world.disconnect();
    overlay.drag_from = null;
    overlay.move_end = false;
}

export fn addTrain() void {
    const service = &world.services[world.selected];
    const added = world.addTrain();
    if (!added and service.line != null and service.train_count < sim.max_trains) {
        overlay.rejected_cost = sim.train_price;
    } else {
        overlay.rejected_cost = null;
    }
    notice_left_s = notice_duration_s;
}

/// Retires the newest train, which stops its running cost. The track stays.
export fn retireTrain() void {
    const service = &world.services[world.selected];
    if (service.train_count > 0) {
        const retired = operating.retire(&world, service, service.train_count - 1);
        assert(retired);
    }
    overlay.rejected_cost = null;
}

export fn nextLine() void {
    if (overlay.drag_from == null) world.selected = 1 - world.selected;
}

export fn selectedLine() usize {
    return world.selected;
}

/// A line without track is different from one with all its trains retired.
export fn trainCount() i32 {
    const service = &world.services[world.selected];
    return if (service.line == null) -1 else @intCast(service.train_count);
}

export fn trainLimit() usize {
    return sim.max_trains;
}

export fn trainPrice() u32 {
    return sim.train_price;
}

export fn paused() bool {
    return overlay.paused;
}

export fn delivered() u32 {
    return world.delivered;
}

export fn vertexData() [*]const scene.Vertex {
    return &vertices;
}

/// Draws one animation frame `frame_s` seconds after the previous one. The simulation steps in
/// fixed steps with the native host, and the camera and notice follow the capped frame time.
export fn frame(frame_s: f64) usize {
    assert(frame_s >= 0);
    const dt_s: f32 = @floatCast(@min(frame_s, FixedStep.frame_s_max));
    camera.update(dt_s, pointer, 0, sim.splat(0));
    pick();
    if (!overlay.paused) fixed_step.advance(&world, frame_s);
    notice_left_s -= dt_s;
    if (overlay.rejected_cost) |cost| {
        if (notice_left_s <= 0 or world.balance >= cost) overlay.rejected_cost = null;
    }
    var drawing: scene.Scene = .{ .vertices = &vertices };
    drawing.drawWorld(&world, overlay, camera);
    return drawing.len;
}
