//! mini-fever: drag from one station to another to build a line, then watch the train
//! carry passengers back and forth.
const std = @import("std");
const c = @import("c");
const sim = @import("sim.zig");
const scene = @import("scene.zig");
const board_view = @import("board.zig");
const endpoint = @import("endpoint.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const frame = @import("frame.zig");
const Live = @import("live.zig");
const vk = @import("vk.zig");
const Renderer = vk.Renderer;
const Server = @import("debug_server.zig").Server;
const audio = @import("audio.zig");
const ui = @import("ui.zig");
const title = @import("title.zig");
const panel = @import("panel.zig");

var player = @import("Player.zig"){};
var vertex_storage: [vk.max_vertices]scene.Vertex = undefined;
var scroll: f32 = 0;
var quitting = std.atomic.Value(bool).init(false);

fn requestExit(_: std.posix.SIG) callconv(.c) void {
    quitting.store(true, .monotonic);
}

fn onScroll(_: ?*c.GLFWwindow, _: f64, y: f64) callconv(.c) void {
    scroll += @floatCast(y);
}

pub fn main(init: std.process.Init.Minimal) !void {
    if (c.glfwInit() != c.GLFW_TRUE) return error.GlfwInitFailed;
    defer c.glfwTerminate();
    if (c.glfwVulkanSupported() != c.GLFW_TRUE) return error.VulkanNotSupported;

    c.glfwWindowHint(c.GLFW_CLIENT_API, c.GLFW_NO_API);
    const window = c.glfwCreateWindow(1280, 720, "mini fever", null, null) orelse return error.WindowCreationFailed;
    defer c.glfwDestroyWindow(window);
    // Report a press even when the button is released again before the next poll.
    c.glfwSetInputMode(window, c.GLFW_STICKY_MOUSE_BUTTONS, c.GLFW_TRUE);
    c.glfwSetInputMode(window, c.GLFW_STICKY_KEYS, c.GLFW_TRUE);
    _ = c.glfwSetScrollCallback(window, onScroll);

    var renderer = try Renderer.init(window);
    defer renderer.deinit();

    var music = @import("Music.zig"){};
    player.target.store(music.gain(), .monotonic);
    if (!audio.init(&player)) std.log.warn("Audio unavailable, continuing without music", .{});
    defer audio.deinit();

    // Leave cleanup to the game loop so terminal exits also remove the socket.
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = requestExit },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    for ([_]std.posix.SIG{ .INT, .TERM, .HUP }) |sig| std.posix.sigaction(sig, &action, null);

    const debug = init.environ.getPosix("MINI_FEVER_DEBUG") orelse "";
    var server: ?Server = if (std.mem.eql(u8, debug, "0")) null else try Server.init();
    defer if (server) |*s| s.deinit();

    var world = sim.World.init(c.glfwGetTimerValue());
    var playing = false;
    var live = Live{ .dir = init.environ.getPosix("MINI_FEVER_LIVE") orelse "" };
    defer live.close();
    var camera = scene.Camera{};
    var pan_from: ?sim.Vec2 = null;
    var drag_from: ?usize = null;
    var move_end = false;
    var rejected_cost: ?u64 = null;
    var notice_until: f64 = 0;
    var paused = false;
    var buttons = Edges{};
    var keys = Edges{};
    var shown_score: ?[2]u32 = null;
    var title_ui = ui.Ui{};
    const hand = c.glfwCreateStandardCursor(c.GLFW_POINTING_HAND_CURSOR);
    defer c.glfwDestroyCursor(hand);
    var last = c.glfwGetTime();

    while (!quitting.load(.monotonic) and c.glfwWindowShouldClose(window) == c.GLFW_FALSE) {
        c.glfwPollEvents();
        if (server) |*s| if (s.poll(&world, &paused, &playing, &music)) c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
        defer player.target.store(music.gain(), .monotonic);
        const now = c.glfwGetTime();
        const dt: f32 = @floatCast(@min(now - last, 0.1));
        last = now;

        // Sample sticky controls on both screens so title input never becomes a map gesture.
        const left = buttons.update(0, c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_LEFT));
        const right = buttons.update(1, c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_RIGHT));
        const middle = buttons.update(2, c.glfwGetMouseButton(window, c.GLFW_MOUSE_BUTTON_MIDDLE));
        const remove = keys.update(0, c.glfwGetKey(window, c.GLFW_KEY_BACKSPACE));
        const pause = keys.update(1, c.glfwGetKey(window, c.GLFW_KEY_SPACE));
        const restart = keys.update(2, c.glfwGetKey(window, c.GLFW_KEY_R));
        const add_train = keys.update(3, c.glfwGetKey(window, c.GLFW_KEY_T));
        const fit = keys.update(4, c.glfwGetKey(window, c.GLFW_KEY_0));
        const freight = keys.update(5, c.glfwGetKey(window, c.GLFW_KEY_F));
        const next_line = keys.update(6, c.glfwGetKey(window, c.GLFW_KEY_TAB));
        const shift = c.glfwGetKey(window, c.GLFW_KEY_LEFT_SHIFT) == c.GLFW_PRESS or c.glfwGetKey(window, c.GLFW_KEY_RIGHT_SHIFT) == c.GLFW_PRESS;
        if (c.glfwGetKey(window, c.GLFW_KEY_ESCAPE) == c.GLFW_PRESS) c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
        if (!playing) {
            scroll = 0;
            const pointer = windowPointer(window);
            var drawing = scene.Scene{ .vertices = &vertex_storage };
            const size = title_ui.begin(&drawing, pointer.window, title.design, pointer.at, left);
            playing = title.draw(&drawing, &title_ui, size, @floatCast(now));
            c.glfwSetCursor(window, if (title_ui.hand and !playing) hand else null);
            try renderer.draw(drawing.items(), size, title.background);
            continue;
        }

        try renderer.ensurePanel();
        const board = boardInput(window);
        const pointer = board.pointer;
        const captured = panel.frame(board.header_bottom, &world, &music);
        if (rejected_cost) |cost| {
            if (now >= notice_until or world.balance >= cost) rejected_cost = null;
        }
        const over_map = !captured and scene.overMap(pointer);
        if (fit == .pressed) {
            camera.target = board_view.fit_zoom;
            camera.anchor = scene.board_size * sim.splat(0.5);
        }
        const pan = if (pan_from) |start| pointer - start else sim.splat(0);
        camera.update(dt, pointer, if (over_map) scroll else 0, pan);
        scroll = 0;
        const cursor = camera.unproject(pointer);
        const hover = if (over_map) world.stationAt(cursor, @max(board_view.pick_radius, 16 / camera.zoom)) else null;

        // Choose the gesture once, so passing over a station never steals a pan.
        // The line controls act on one line at a time. Keep it for the length of a drag.
        if (next_line == .pressed and drag_from == null) world.selected = 1 - world.selected;
        if (over_map and left == .pressed and pan_from == null) {
            drag_from = hover;
            // Shift on a line end moves that end; any other drag extends as before.
            move_end = if (hover) |from| shift and endpoint.anchor(&world.services[world.selected], from) != null else false;
        }
        if (over_map and (middle == .pressed or (left == .pressed and hover == null))) pan_from = pointer;
        if (pan_from != null) pan_from = if (buttons.down[2] or (buttons.down[0] and drag_from == null)) pointer else null;
        if (left == .released) {
            if (drag_from) |a| if (hover) |b| {
                const service = &world.services[world.selected];
                if (move_end) {
                    if (endpoint.cost(&world, service, a, b)) |cost| {
                        rejected_cost = if (endpoint.move(&world, service, a, b)) null else cost;
                        notice_until = now + 3;
                    }
                } else if (!world.connect(a, b) and world.canConnect(a, b)) {
                    rejected_cost = world.connectionCost(a, b);
                    notice_until = now + 3;
                } else rejected_cost = null;
            };
            drag_from = null;
            move_end = false;
        }
        // Right-click a line to remove it, or press Backspace to remove the selected one.
        if (right == .pressed and over_map and drag_from == null) {
            if (network.lineAt(&world, cursor, 24)) |index| {
                world.selected = index;
                world.disconnect();
            }
        }
        if (remove == .pressed) world.disconnect();
        if (pause == .pressed) paused = !paused;
        if (freight == .pressed) world.services[world.selected].freight.toggle();
        if (add_train == .pressed) {
            const service = &world.services[world.selected];
            // Shift+T retires the newest train, which stops its running cost. The track stays.
            if (shift) {
                if (service.train_count > 0) _ = operating.retire(&world, service, service.train_count - 1);
                rejected_cost = null;
            } else if (!world.addTrain() and service.line != null and service.train_count < sim.max_trains) {
                rejected_cost = sim.train_price;
                notice_until = now + 3;
            } else rejected_cost = null;
        }
        if (restart == .pressed) {
            world = sim.World.init(c.glfwGetTimerValue());
            rejected_cost = null;
            drag_from = null;
            move_end = false;
            camera = .{};
            pan_from = null;
        }

        if (!paused) world.update(dt);

        const score = [2]u32{ world.delivered, world.missed };
        if (shown_score == null or !std.mem.eql(u32, &shown_score.?, &score)) {
            shown_score = score;
            var caption: [128]u8 = undefined;
            const text = std.mem.print(caption[0 .. caption.len - 1], "mini fever  |  delivered {d}  |  gave up {d}", .{ score[0], score[1] }) catch unreachable;
            caption[text.len] = 0;
            c.glfwSetWindowTitle(window, &caption);
        }

        if (live.dir.len != 0) live.poll();
        var view = frame.Frame{
            .world = &world,
            .camera = camera,
            .ui = .{ .cursor = cursor, .hover = hover, .drag_from = drag_from, .paused = paused, .rejected_cost = rejected_cost, .move_end = move_end },
            .vertices = &vertex_storage,
        };
        const count = live.draw(&view);
        try renderer.draw(vertex_storage[0..count], scene.board_size, view.background);
    }
}

/// Turns polled button states into press and release events.
const Edges = struct {
    down: [8]bool = @splat(false),

    fn update(e: *Edges, slot: usize, state: c_int) ui.Edge {
        const was = e.down[slot];
        e.down[slot] = state == c.GLFW_PRESS;
        if (e.down[slot] == was) return .none;
        return if (e.down[slot]) .pressed else .released;
    }
};

/// The cursor and the window size, both in window coordinates.
fn windowPointer(window: *c.GLFWwindow) struct { at: sim.Vec2, window: sim.Vec2 } {
    var x: f64 = 0;
    var y: f64 = 0;
    c.glfwGetCursorPos(window, &x, &y);
    var w: c_int = 0;
    var h: c_int = 0;
    c.glfwGetWindowSize(window, &w, &h);
    return .{ .at = .{ @floatCast(x), @floatCast(y) }, .window = .{ @floatFromInt(@max(w, 1)), @floatFromInt(@max(h, 1)) } };
}

/// Undo the window fit and centering before applying the inverse camera.
fn boardInput(window: *c.GLFWwindow) struct { pointer: sim.Vec2, header_bottom: f32 } {
    const pointer = windowPointer(window);
    const size = pointer.window;
    const scale = @min(size[0] / scene.board_size[0], size[1] / scene.board_size[1]);
    const offset = (size - scene.board_size * sim.splat(scale)) * sim.splat(0.5);
    return .{
        .pointer = (pointer.at - offset) / sim.splat(scale),
        .header_bottom = offset[1] + scene.top_bar * scale,
    };
}
