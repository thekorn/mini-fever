//! Event-driven browser host for the same simulation and triangle stream as Vulkan.
const sim = @import("sim.zig");
const scene = @import("scene.zig");
const board = @import("board.zig");
const endpoint = @import("endpoint.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const title = @import("title.zig");
const controls = @import("ui.zig");

var vertices: [1 << 18]scene.Vertex = undefined;
var world: sim.World = undefined;
var camera: scene.Camera = .{};
var ui: scene.Ui = .{ .cursor = .{ 0, 0 }, .hover = null, .drag_from = null, .paused = false, .rejected_cost = null };
var pointer: sim.Vec2 = .{ -1, -1 };
var panning = false;
var notice_left: f32 = 0;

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
    const edge: controls.Edge = if (press_edge) .pressed else if (release_edge) .released else .none;
    const size = title_ui.begin(&drawing, title_window, title.design, .{ x, y }, edge);
    if (title.draw(&drawing, &title_ui, size, time)) return 0;
    return drawing.len;
}

export fn start(seed: u32) void {
    world = sim.World.init(seed);
    camera = .{};
    cancel();
    ui.rejected_cost = null;
    ui.paused = false;
}

fn pick() void {
    ui.cursor = camera.unproject(pointer);
    ui.hover = if (scene.overMap(pointer)) world.stationAt(ui.cursor, @max(board.pick_radius, 16 / camera.zoom)) else null;
}

export fn move(x: f32, y: f32) void {
    const previous = pointer;
    pointer = .{ x, y };
    if (panning) camera.update(0, pointer, 0, pointer - previous);
    pick();
}

export fn press(button: u32, shift: bool) void {
    if (!scene.overMap(pointer)) return;
    switch (button) {
        0 => if (ui.hover) |station| {
            ui.drag_from = station;
            ui.move_end = shift and endpoint.anchor(&world.services[world.selected], station) != null;
        } else {
            panning = true;
        },
        1 => panning = true,
        2 => if (network.lineAt(&world, ui.cursor, 24)) |index| {
            world.selected = index;
            world.disconnect();
        },
        else => {},
    }
}

export fn cancel() void {
    panning = false;
    ui.drag_from = null;
    ui.move_end = false;
}

export fn release() void {
    defer cancel();
    const from = ui.drag_from orelse return;
    const to = ui.hover orelse return;
    const service = &world.services[world.selected];
    if (ui.move_end) {
        const cost = endpoint.cost(&world, service, from, to) orelse return;
        ui.rejected_cost = if (endpoint.move(&world, service, from, to)) null else cost;
    } else {
        ui.rejected_cost = if (!world.connect(from, to) and world.canConnect(from, to)) world.connectionCost(from, to) else null;
    }
    notice_left = 3;
}

export fn zoom(scroll: f32) void {
    if (scene.overMap(pointer)) camera.update(0, pointer, scroll, sim.splat(0));
}

export fn fit() void {
    camera.target = board.fit_zoom;
    camera.anchor = scene.map_center;
}

export fn pause() void {
    ui.paused = !ui.paused;
}

export fn disconnect() void {
    world.disconnect();
}

export fn addTrain() void {
    const service = &world.services[world.selected];
    ui.rejected_cost = if (!world.addTrain() and service.line != null and service.train_count < sim.max_trains) sim.train_price else null;
    notice_left = 3;
}

export fn retireTrain() void {
    const service = &world.services[world.selected];
    if (service.train_count > 0) _ = operating.retire(&world, service, service.train_count - 1);
    ui.rejected_cost = null;
}

export fn nextLine() void {
    if (ui.drag_from == null) world.selected = 1 - world.selected;
}

export fn toggleFreight() void {
    world.services[world.selected].freight.toggle();
}

export fn delivered() u32 {
    return world.delivered;
}

export fn vertexData() [*]const scene.Vertex {
    return &vertices;
}

export fn frame(dt: f32) usize {
    camera.update(dt, pointer, 0, sim.splat(0));
    pick();
    if (!ui.paused) world.update(dt);
    notice_left -= dt;
    if (ui.rejected_cost) |cost| {
        if (notice_left <= 0 or world.balance >= cost) ui.rejected_cost = null;
    }
    var drawing: scene.Scene = .{ .vertices = &vertices };
    drawing.drawWorld(&world, ui, camera);
    return drawing.len;
}
