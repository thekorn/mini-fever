//! The state of one game on the map, and how a frame of ordered input changes it. A restart
//! resets all of it except the pause and the buttons held down.
const std = @import("std");
const assert = std.debug.assert;
const sim = @import("sim.zig");
const scene = @import("scene.zig");
const board_view = @import("board.zig");
const endpoint = @import("endpoint.zig");
const network = @import("network.zig");
const operating = @import("operating.zig");
const input = @import("input.zig");

world: sim.World,
fixed_step: @import("FixedStep.zig") = .{},
camera: scene.Camera = .{},
gesture: Gesture = .{},
notice: Notice = .{},
paused: bool = false,
/// The buttons down after the last edge a frame applied.
held: std.EnumArray(input.Button, bool) = .initFill(false),

const Game = @This();

/// How long a rejected purchase stays on screen, unless the balance covers it sooner.
const notice_duration_s = 3;

/// One frame of map input, in board coordinates.
pub const MapInput = struct {
    /// Button edges and commands since the previous frame, oldest first.
    events: []const input.Event,
    /// Where the pointer is now. Each button edge carries where it happened.
    pointer: sim.Vec2,
    /// A panel window claims the pointer, so it is not over the map.
    panel_captured: bool,
    scroll_steps: f32,
    now_s: f64,
    dt_s: f32,
    /// Seeds the next world if the frame restarts the game.
    seed: u64,
};

/// Where a pointer position lands on the board under the current camera.
pub const Pointing = struct {
    cursor: sim.Vec2,
    hover: ?usize,
};

/// A pan or a drag from a station, carried from the press to the release.
pub const Gesture = struct {
    pan_from: ?sim.Vec2 = null,
    drag_from: ?usize = null,
    /// The drag moves the end of the line it started on instead of extending it.
    move_end: bool = false,
};

/// The price of the last purchase the balance could not cover.
pub const Notice = struct {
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

/// Applies one frame of map input: the camera moves first, then each button edge and
/// command applies in the order the player made them, at its own position and Shift state.
/// Returns where the pointer is now, for drawing.
pub fn applyInput(game: *Game, frame: MapInput) Pointing {
    assert(frame.events.len <= input.event_count_max);
    // The panel may have spent or earned money this frame, so expire against the new balance.
    game.notice.expire(frame.now_s, game.world.balance);
    const scroll = if (overMap(frame.pointer, frame.panel_captured)) frame.scroll_steps else 0;
    game.camera.update(frame.dt_s, frame.pointer, scroll, sim.splat(0));
    for (frame.events) |event| {
        switch (event) {
            .cancel => game.cancel(),
            .button => |edge| game.applyButton(frame, edge),
            .command => |command| game.applyCommand(frame, command),
        }
    }
    game.panTo(frame.pointer);
    return game.pointAt(frame.pointer, frame.panel_captured);
}

/// Drops the gesture and forgets held buttons, as when the window loses focus.
pub fn cancel(game: *Game) void {
    game.gesture = .{};
    game.held = .initFill(false);
}

pub fn overlay(game: *const Game, pointing: Pointing) scene.Ui {
    return .{
        .cursor = pointing.cursor,
        .hover = pointing.hover,
        .drag_from = game.gesture.drag_from,
        .paused = game.paused,
        .rejected_cost = game.notice.rejected_cost,
        .move_end = game.gesture.move_end,
    };
}

/// A pan ends at the release position, even if the pointer has moved on by the next draw.
fn panTo(game: *Game, position: sim.Vec2) void {
    const start = game.gesture.pan_from orelse return;
    game.camera.update(0, position, 0, position - start);
    game.gesture.pan_from = position;
}

fn pointAt(game: *Game, position: sim.Vec2, panel_captured: bool) Pointing {
    const cursor = game.camera.unproject(position);
    const pick_radius = @max(board_view.pick_radius, 16 / game.camera.zoom);
    return .{
        .cursor = cursor,
        .hover = if (overMap(position, panel_captured))
            game.world.stationAt(cursor, pick_radius)
        else
            null,
    };
}

fn overMap(position: sim.Vec2, panel_captured: bool) bool {
    if (panel_captured) return false;
    return scene.overMap(position);
}

fn applyButton(game: *Game, frame: MapInput, edge: input.ButtonEdge) void {
    game.panTo(edge.position);
    game.held.set(edge.button, edge.down);
    const pointing = game.pointAt(edge.position, frame.panel_captured);
    if (edge.down) {
        if (overMap(edge.position, frame.panel_captured)) game.pressButton(edge, pointing);
    } else if (edge.button == .left) {
        game.finishDrag(pointing.hover, frame.now_s);
    }
    if (game.gesture.pan_from != null and !game.panHeld()) game.gesture.pan_from = null;
}

/// Chooses the gesture once at the press, so passing over a station never steals a pan.
fn pressButton(game: *Game, edge: input.ButtonEdge, pointing: Pointing) void {
    assert(edge.down);
    const gesture = &game.gesture;
    switch (edge.button) {
        .left => {
            if (gesture.pan_from != null) return;
            if (pointing.hover) |from| {
                // The line controls act on one line at a time. Keep it for the drag.
                gesture.drag_from = from;
                // Shift on a line end moves that end; any other drag extends the line.
                gesture.move_end = edge.shift and
                    endpoint.anchor(game.selectedService(), from) != null;
            } else {
                gesture.drag_from = null;
                gesture.move_end = false;
                gesture.pan_from = edge.position;
            }
        },
        .middle => gesture.pan_from = edge.position,
        .right => {
            // Right-click a line to remove it.
            if (gesture.drag_from != null) return;
            if (network.lineAt(&game.world, pointing.cursor, 24)) |index| {
                game.world.selected = index;
                game.world.disconnect();
            }
        },
    }
}

fn panHeld(game: *const Game) bool {
    if (game.held.get(.middle)) return true;
    if (game.held.get(.left)) return game.gesture.drag_from == null;
    return false;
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

fn applyCommand(game: *Game, frame: MapInput, command: input.CommandPress) void {
    switch (command.command) {
        .remove_line => {
            // Backspace removes the selected line and drops the drag, so a later release
            // never builds track once the line is gone.
            game.world.disconnect();
            game.gesture.drag_from = null;
            game.gesture.move_end = false;
        },
        .pause => game.paused = !game.paused,
        .restart => game.restart(frame.seed),
        .train => {
            // Shift held with T retires a train instead of buying one.
            if (command.shift) {
                game.retireTrain();
            } else {
                game.addTrain(frame.now_s);
            }
        },
        .fit => {
            game.camera.target = board_view.fit_zoom;
            game.camera.anchor = scene.board_size * sim.splat(0.5);
        },
        .next_line => {
            // Tab flips between the two lines, but not during a drag.
            comptime assert(sim.max_services == 2);
            if (game.gesture.drag_from == null) game.world.selected = 1 - game.world.selected;
        },
    }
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
    game.fixed_step = .{};
    game.camera = .{};
    game.gesture = .{};
    game.notice.clear();
}

fn selectedService(game: *Game) *sim.Service {
    return &game.world.services[game.world.selected];
}
