//! mini-fever: drag from one station to another to build a line, then watch the train
//! carry passengers back and forth.
const std = @import("std");
const assert = std.debug.assert;
const c = @import("c");
const sim = @import("sim.zig");
const scene = @import("scene.zig");
const board_view = @import("board.zig");
const endpoint = @import("endpoint.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const Frame = @import("Frame.zig");
const Live = @import("Live.zig");
const vk = @import("vk.zig");
const Renderer = vk.Renderer;
const Server = @import("debug_server.zig").Server;
const audio = @import("audio.zig");
const ui = @import("ui.zig");
const title = @import("title.zig");
const panel = @import("panel.zig");
const Music = @import("Music.zig");

var player = @import("Player.zig"){};
var vertex_storage: [board_view.vertex_count_max]scene.Vertex = undefined;
/// Wheel steps the scroll callback collected since a frame last took them.
var scroll_steps: f32 = 0;
/// The window lost focus since a frame last checked. GLFW then releases every held button,
/// which is not the player letting go.
var focus_lost = false;
var quitting = std.atomic.Value(bool).init(false);

/// How long a rejected purchase stays on screen, unless the balance covers it sooner.
const notice_duration_s = 3;
/// Caps one frame's step, so a stall does not jump the simulation ahead.
const frame_dt_s_max = 0.1;
/// Bounds the wait for events while minimized to one frame at 60 Hz. The debug server takes one
/// command per frame and counts its quit timeout in frames, so both keep their visible timing.
const hidden_wait_s_max = 1.0 / 60.0;

comptime {
    // A shorter wait than the step cap means minimized frames still advance in real time.
    assert(hidden_wait_s_max < frame_dt_s_max);
}

fn requestExit(_: std.posix.SIG) callconv(.c) void {
    quitting.store(true, .monotonic);
}

fn onScroll(_: ?*c.GLFWwindow, _: f64, y_steps: f64) callconv(.c) void {
    scroll_steps += @floatCast(y_steps);
}

fn onFocus(_: ?*c.GLFWwindow, focused: c_int) callconv(.c) void {
    // Latch the loss, so focusing back before the next poll still cancels the gesture.
    if (focused == c.GLFW_FALSE) focus_lost = true;
}

/// Native startup: opens the window, renderer, audio, and debug socket, then hands them to the
/// frame loop. Each is released here in reverse order once the loop ends.
pub fn main(init: std.process.Init.Minimal) !void {
    if (c.glfwInit() != c.GLFW_TRUE) return error.GlfwInitFailed;
    defer c.glfwTerminate();
    if (c.glfwVulkanSupported() != c.GLFW_TRUE) return error.VulkanNotSupported;

    const window = try createWindow();
    defer c.glfwDestroyWindow(window);

    var renderer = try Renderer.init(window);
    defer renderer.deinit();

    var music = Music{};
    player.target.store(music.gain(), .monotonic);
    if (!audio.init(&player)) std.log.warn("Audio unavailable, continuing without music", .{});
    defer audio.deinit();

    installExitHandlers();

    const debug_setting = init.environ.getPosix("MINI_FEVER_DEBUG") orelse "";
    var server: ?Server = if (std.mem.eql(u8, debug_setting, "0")) null else try Server.init();
    defer if (server) |*debug_server| debug_server.deinit();

    var game: Game = .{ .world = undefined };
    game.world.init(c.glfwGetTimerValue());
    var live = Live{ .dir = init.environ.getPosix("MINI_FEVER_LIVE") orelse "" };
    defer live.close();
    const hand_cursor = c.glfwCreateStandardCursor(c.GLFW_POINTING_HAND_CURSOR);
    defer c.glfwDestroyCursor(hand_cursor);

    try run(.{
        .window = window,
        .renderer = &renderer,
        .server = if (server) |*debug_server| debug_server else null,
        .music = &music,
        .live = &live,
        .hand_cursor = hand_cursor,
    }, &game);
}

fn createWindow() !*c.GLFWwindow {
    c.glfwWindowHint(c.GLFW_CLIENT_API, c.GLFW_NO_API);
    const window = c.glfwCreateWindow(1280, 720, "mini fever", null, null) orelse
        return error.WindowCreationFailed;
    // Report a press even when the button is released again before the next poll.
    c.glfwSetInputMode(window, c.GLFW_STICKY_MOUSE_BUTTONS, c.GLFW_TRUE);
    c.glfwSetInputMode(window, c.GLFW_STICKY_KEYS, c.GLFW_TRUE);
    _ = c.glfwSetScrollCallback(window, onScroll);
    _ = c.glfwSetWindowFocusCallback(window, onFocus);
    return window;
}

/// Signals only ask the loop to stop, leaving cleanup to `main` so terminal exits also remove
/// the socket.
fn installExitHandlers() void {
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = requestExit },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    for ([_]std.posix.SIG{ .INT, .TERM, .HUP }) |sig| std.posix.sigaction(sig, &action, null);
}

/// What the frame loop drives. `main` creates and releases all of it.
const Native = struct {
    window: *c.GLFWwindow,
    renderer: *Renderer,
    server: ?*Server,
    music: *Music,
    live: *Live,
    hand_cursor: ?*c.GLFWcursor,
};

/// Runs frames until the window closes, Escape is pressed, a signal arrives, or the debug
/// client quits.
fn run(native: Native, game: *Game) !void {
    const window = native.window;
    var playing = false;
    var controls_held = ControlsHeld{};
    var score_shown: ?Score = null;
    var title_ui = ui.Ui{};
    var last_time_s = c.glfwGetTime();

    while (!quitting.load(.monotonic) and c.glfwWindowShouldClose(window) == c.GLFW_FALSE) {
        c.glfwPollEvents();
        if (native.server) |debug_server| {
            if (debug_server.poll(&game.world, &game.paused, &playing, native.music)) {
                c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
            }
        }
        defer player.target.store(native.music.gain(), .monotonic);
        const now_s = c.glfwGetTime();
        const dt_s: f32 = @floatCast(@min(now_s - last_time_s, frame_dt_s_max));
        last_time_s = now_s;

        // Consume sticky input even while minimized so it cannot replay on restore.
        var controls = controls_held.sample(window);
        const hidden = windowHidden(window);
        if (focus_lost or hidden) {
            // Cancel before moving the camera or interpreting releases synthesized by GLFW.
            game.gesture = .{};
            title_ui.active = null;
            controls.buttons = .initFill(.none);
            scroll_steps = 0;
            focus_lost = false;
        }
        if (hidden) {
            // Nothing can be seen or clicked, so only the simulation moves on until a restore.
            if (playing) advance(window, game, &score_shown, dt_s);
            c.glfwWaitEventsTimeout(hidden_wait_s_max);
            continue;
        }

        if (c.glfwGetKey(window, c.GLFW_KEY_ESCAPE) == c.GLFW_PRESS) {
            c.glfwSetWindowShouldClose(window, c.GLFW_TRUE);
        }
        if (playing) {
            try playFrame(native, game, &score_shown, .{
                .controls = controls,
                .now_s = now_s,
                .dt_s = dt_s,
            });
        } else {
            scroll_steps = 0;
            playing = try drawTitle(window, native.renderer, &title_ui, native.hand_cursor, .{
                .left = controls.buttons.get(.left),
                .now_s = now_s,
            });
        }
    }
}

/// One frame on the map: input, simulation, then drawing.
fn playFrame(
    native: Native,
    game: *Game,
    score_shown: *?Score,
    input: struct { controls: Controls, now_s: f64, dt_s: f32 },
) !void {
    // Input: the panel claims the pointer first, then the map takes gestures and keys.
    try native.renderer.ensurePanel();
    const pointer = boardPointer(native.window);
    const panel_captured = panel.frame(pointer.header_bottom, &game.world, native.music);
    const pointing = game.applyInput(.{
        .controls = input.controls,
        .pointer = pointer.position,
        .over_map = !panel_captured and scene.overMap(pointer.position),
        .scroll_steps = scroll_steps,
        .now_s = input.now_s,
        .dt_s = input.dt_s,
    });
    scroll_steps = 0;

    advance(native.window, game, score_shown, input.dt_s);

    // Drawing.
    if (native.live.dir.len != 0) native.live.poll();
    var view = Frame{
        .world = &game.world,
        .camera = game.camera,
        .ui = game.overlay(pointing),
        .vertices = &vertex_storage,
    };
    const vertex_count = native.live.draw(&view);
    try native.renderer.draw(vertex_storage[0..vertex_count], scene.board_size, view.background);
}

/// Steps the simulation unless paused and keeps the score in the window title current.
fn advance(window: *c.GLFWwindow, game: *Game, score_shown: *?Score, dt_s: f32) void {
    assert(dt_s >= 0);
    assert(dt_s <= frame_dt_s_max);
    if (!game.paused) game.world.update(dt_s);
    showScore(window, score_shown, &game.world);
}

/// A minimized window has nothing to draw. Some platforms shrink its framebuffer to zero.
/// Others, such as X11, keep the size and only flag the window, yet rendering still costs a
/// full frame there.
fn windowHidden(window: *c.GLFWwindow) bool {
    if (c.glfwGetWindowAttrib(window, c.GLFW_ICONIFIED) == c.GLFW_TRUE) return true;
    var width: c_int = 0;
    var height: c_int = 0;
    c.glfwGetFramebufferSize(window, &width, &height);
    if (width == 0) return true;
    return height == 0;
}

/// The state of one game on the map. A restart resets all of it except the pause.
const Game = struct {
    world: sim.World,
    camera: scene.Camera = .{},
    gesture: Gesture = .{},
    notice: Notice = .{},
    paused: bool = false,

    /// Applies one frame of map input in the order players rely on: camera first, then
    /// gestures, then key commands.
    fn applyInput(game: *Game, input: MapInput) Pointing {
        // The panel may have spent or earned money this frame, so expire against the new balance.
        game.notice.expire(input.now_s, game.world.balance);
        game.steerCamera(input);
        const cursor = game.camera.unproject(input.pointer);
        const pick_radius = @max(board_view.pick_radius, 16 / game.camera.zoom);
        const pointing = Pointing{
            .cursor = cursor,
            .hover = if (input.over_map) game.world.stationAt(cursor, pick_radius) else null,
        };
        game.applyGestures(input, pointing);
        game.applyCommands(input);
        return pointing;
    }

    fn steerCamera(game: *Game, input: MapInput) void {
        if (input.controls.commands.get(.fit) == .pressed) {
            game.camera.target = board_view.fit_zoom;
            game.camera.anchor = scene.board_size * sim.splat(0.5);
        }
        const pan = if (game.gesture.pan_from) |start| input.pointer - start else sim.splat(0);
        const scroll = if (input.over_map) input.scroll_steps else 0;
        game.camera.update(input.dt_s, input.pointer, scroll, pan);
    }

    fn applyGestures(game: *Game, input: MapInput, pointing: Pointing) void {
        const controls = input.controls;
        const left = controls.buttons.get(.left);
        const gesture = &game.gesture;
        // Choose the gesture once, so passing over a station never steals a pan.
        // The line controls act on one line at a time. Keep it for the length of a drag.
        if (controls.commands.get(.next_line) == .pressed and gesture.drag_from == null) {
            // Tab flips between the two lines.
            comptime assert(sim.max_services == 2);
            game.world.selected = 1 - game.world.selected;
        }
        if (input.over_map and left == .pressed and gesture.pan_from == null) {
            gesture.drag_from = pointing.hover;
            // Shift on a line end moves that end; any other drag extends as before.
            gesture.move_end = if (pointing.hover) |from|
                controls.shift and endpoint.anchor(game.selectedService(), from) != null
            else
                false;
        }
        const pan_pressed = controls.buttons.get(.middle) == .pressed or
            (left == .pressed and pointing.hover == null);
        if (input.over_map and pan_pressed) gesture.pan_from = input.pointer;
        if (gesture.pan_from != null) {
            const held = controls.held;
            const pan_held = held.get(.middle) or (held.get(.left) and gesture.drag_from == null);
            gesture.pan_from = if (pan_held) input.pointer else null;
        }
        // Backspace removes the selected line and drops the drag, even one pressed or released
        // in this frame, so its release never builds track once the line is gone.
        if (controls.commands.get(.remove_line) == .pressed) {
            game.world.disconnect();
            gesture.drag_from = null;
            gesture.move_end = false;
            return;
        }
        if (left == .released) game.finishDrag(pointing.hover, input.now_s);
        // Right-click a line to remove it.
        const right = controls.buttons.get(.right);
        if (right == .pressed and input.over_map and gesture.drag_from == null) {
            if (network.lineAt(&game.world, pointing.cursor, 24)) |index| {
                game.world.selected = index;
                game.world.disconnect();
            }
        }
    }

    fn finishDrag(game: *Game, hover: ?usize, now_s: f64) void {
        defer {
            game.gesture.drag_from = null;
            game.gesture.move_end = false;
        }
        const from = game.gesture.drag_from orelse return;
        const to = hover orelse return;
        const service = game.selectedService();
        if (game.gesture.move_end) {
            const cost = endpoint.cost(&game.world, service, from, to) orelse return;
            const moved = endpoint.move(&game.world, service, from, to);
            game.notice.show(if (moved) null else cost, now_s);
        } else if (!game.world.connect(from, to) and game.world.canConnect(from, to)) {
            game.notice.show(game.world.connectionCost(from, to), now_s);
        } else {
            game.notice.clear();
        }
    }

    fn applyCommands(game: *Game, input: MapInput) void {
        const commands = input.controls.commands;
        if (commands.get(.pause) == .pressed) game.paused = !game.paused;
        if (commands.get(.freight) == .pressed) game.selectedService().freight.toggle();
        if (commands.get(.train) == .pressed) {
            if (input.controls.shift) {
                game.retireTrain();
            } else {
                game.addTrain(input.now_s);
            }
        }
        if (commands.get(.restart) == .pressed) game.restart(c.glfwGetTimerValue());
    }

    fn addTrain(game: *Game, now_s: f64) void {
        const service = game.selectedService();
        const added = game.world.addTrain();
        if (!added and service.line != null and service.train_count < sim.max_trains) {
            game.notice.show(sim.train_price, now_s);
        } else {
            game.notice.clear();
        }
    }

    /// Retires the newest train, which stops its running cost. The track stays.
    fn retireTrain(game: *Game) void {
        const service = game.selectedService();
        if (service.train_count > 0) {
            const retired = operating.retire(&game.world, service, service.train_count - 1);
            assert(retired);
        }
        game.notice.clear();
    }

    fn restart(game: *Game, seed: u64) void {
        game.world.init(seed);
        game.camera = .{};
        game.gesture = .{};
        game.notice.clear();
    }

    fn selectedService(game: *Game) *sim.Service {
        return &game.world.services[game.world.selected];
    }

    fn overlay(game: *const Game, pointing: Pointing) scene.Ui {
        return .{
            .cursor = pointing.cursor,
            .hover = pointing.hover,
            .drag_from = game.gesture.drag_from,
            .paused = game.paused,
            .rejected_cost = game.notice.rejected_cost,
            .move_end = game.gesture.move_end,
        };
    }
};

/// One frame of map input, in board coordinates.
const MapInput = struct {
    controls: Controls,
    pointer: sim.Vec2,
    /// The pointer is over the map and no panel window has claimed it.
    over_map: bool,
    scroll_steps: f32,
    now_s: f64,
    dt_s: f32,
};

/// Where the pointer lands on the board after this frame's camera move.
const Pointing = struct {
    cursor: sim.Vec2,
    hover: ?usize,
};

/// A pan or a drag from a station, carried from the press to the release.
const Gesture = struct {
    pan_from: ?sim.Vec2 = null,
    drag_from: ?usize = null,
    /// The drag moves the end of the line it started on instead of extending it.
    move_end: bool = false,
};

/// The price of the last purchase the balance could not cover.
const Notice = struct {
    rejected_cost: ?u64 = null,
    until_s: f64 = 0,

    fn show(notice: *Notice, rejected_cost: ?u64, now_s: f64) void {
        notice.rejected_cost = rejected_cost;
        notice.until_s = now_s + notice_duration_s;
    }

    fn clear(notice: *Notice) void {
        notice.rejected_cost = null;
    }

    fn expire(notice: *Notice, now_s: f64, balance: u64) void {
        const cost = notice.rejected_cost orelse return;
        if (now_s >= notice.until_s or balance >= cost) notice.clear();
    }
};

const Button = enum { left, right, middle };
const Command = enum { remove_line, pause, restart, train, fit, freight, next_line };

const button_codes = std.EnumArray(Button, c_int).init(.{
    .left = c.GLFW_MOUSE_BUTTON_LEFT,
    .right = c.GLFW_MOUSE_BUTTON_RIGHT,
    .middle = c.GLFW_MOUSE_BUTTON_MIDDLE,
});
const command_keys = std.EnumArray(Command, c_int).init(.{
    .remove_line = c.GLFW_KEY_BACKSPACE,
    .pause = c.GLFW_KEY_SPACE,
    .restart = c.GLFW_KEY_R,
    .train = c.GLFW_KEY_T,
    .fit = c.GLFW_KEY_0,
    .freight = c.GLFW_KEY_F,
    .next_line = c.GLFW_KEY_TAB,
});

/// One frame of controls: what changed since the previous poll and what is still held.
const Controls = struct {
    buttons: std.EnumArray(Button, ui.Edge),
    commands: std.EnumArray(Command, ui.Edge),
    held: std.EnumArray(Button, bool),
    /// Shift turns a drag from a line end into an end move, and T into a retirement.
    shift: bool,
};

/// The control levels from the previous poll, kept to turn levels into edges.
const ControlsHeld = struct {
    buttons: std.EnumArray(Button, bool) = .initFill(false),
    commands: std.EnumArray(Command, bool) = .initFill(false),

    fn sample(held: *ControlsHeld, window: *c.GLFWwindow) Controls {
        var buttons = std.EnumArray(Button, ui.Edge).initFill(.none);
        for (&held.buttons.values, &buttons.values, button_codes.values) |*down, *edge, code| {
            edge.* = edgeOf(down, c.glfwGetMouseButton(window, code));
        }
        var commands = std.EnumArray(Command, ui.Edge).initFill(.none);
        for (&held.commands.values, &commands.values, command_keys.values) |*down, *edge, key| {
            edge.* = edgeOf(down, c.glfwGetKey(window, key));
        }
        return .{
            .buttons = buttons,
            .commands = commands,
            .held = held.buttons,
            .shift = shiftHeld(window),
        };
    }
};

/// Turns a polled button state into a press or release, remembering the new level.
fn edgeOf(down: *bool, state: c_int) ui.Edge {
    const was_down = down.*;
    down.* = state == c.GLFW_PRESS;
    if (down.* == was_down) return .none;
    return if (down.*) .pressed else .released;
}

fn shiftHeld(window: *c.GLFWwindow) bool {
    if (c.glfwGetKey(window, c.GLFW_KEY_LEFT_SHIFT) == c.GLFW_PRESS) return true;
    return c.glfwGetKey(window, c.GLFW_KEY_RIGHT_SHIFT) == c.GLFW_PRESS;
}

/// Draws the title screen and reports whether the player started a game.
fn drawTitle(
    window: *c.GLFWwindow,
    renderer: *Renderer,
    title_ui: *ui.Ui,
    hand_cursor: ?*c.GLFWcursor,
    input: struct { left: ui.Edge, now_s: f64 },
) !bool {
    const pointer = windowPointer(window);
    var drawing = scene.Scene{ .vertices = &vertex_storage };
    const size = title_ui.begin(
        &drawing,
        pointer.window_size,
        title.design,
        pointer.position,
        input.left,
    );
    const playing = title.draw(&drawing, title_ui, size, @floatCast(input.now_s));
    c.glfwSetCursor(window, if (title_ui.hand and !playing) hand_cursor else null);
    try renderer.draw(drawing.items(), size, title.background);
    return playing;
}

const Score = struct { delivered: u32, missed: u32 };

/// Shows the score in the window title, rewriting it only when the score changes.
fn showScore(window: *c.GLFWwindow, score_shown: *?Score, world: *const sim.World) void {
    const score = Score{ .delivered = world.delivered, .missed = world.missed };
    if (score_shown.*) |shown| {
        if (std.meta.eql(shown, score)) return;
    }
    score_shown.* = score;
    // Two u32 values print in at most 20 digits, so the caption always fits.
    var caption: [128]u8 = undefined;
    const text = std.mem.printSentinel(
        &caption,
        "mini fever  |  delivered {d}  |  gave up {d}",
        .{ score.delivered, score.missed },
        0,
    ) catch unreachable;
    c.glfwSetWindowTitle(window, text.ptr);
}

/// The cursor and the window size, both in window coordinates.
const WindowPointer = struct { position: sim.Vec2, window_size: sim.Vec2 };

fn windowPointer(window: *c.GLFWwindow) WindowPointer {
    var x: f64 = 0;
    var y: f64 = 0;
    c.glfwGetCursorPos(window, &x, &y);
    var width: c_int = 0;
    var height: c_int = 0;
    c.glfwGetWindowSize(window, &width, &height);
    return .{
        .position = .{ @floatCast(x), @floatCast(y) },
        .window_size = .{ @floatFromInt(@max(width, 1)), @floatFromInt(@max(height, 1)) },
    };
}

/// The cursor in board coordinates, and where the header ends in window coordinates.
const BoardPointer = struct { position: sim.Vec2, header_bottom: f32 };

/// Undo the window fit and centering before applying the inverse camera.
fn boardPointer(window: *c.GLFWwindow) BoardPointer {
    const pointer = windowPointer(window);
    const size = pointer.window_size;
    const scale = @min(size[0] / scene.board_size[0], size[1] / scene.board_size[1]);
    const offset = (size - scene.board_size * sim.splat(scale)) * sim.splat(0.5);
    return .{
        .position = (pointer.position - offset) / sim.splat(scale),
        .header_bottom = offset[1] + scene.top_bar * scale,
    };
}
