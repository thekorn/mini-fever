//! Built into the game and also compiled on its own by tools/live.sh.
const board = @import("board.zig");
const scene = @import("scene.zig");
const sim = @import("sim.zig");
const Frame = @This();

world: *const sim.World,
camera: board.Camera,
ui: board.Ui,
vertices: []board.Vertex,
lettering: *@import("Layer.zig"),
playback: @import("ui.zig").Playback = .{},
muted: bool = false,
background: board.Color = undefined,

pub fn draw(frame: *Frame) callconv(.c) usize {
    var drawing = scene.Scene{ .vertices = frame.vertices, .lettering = frame.lettering };
    drawing.drawWorld(frame.world, frame.ui, frame.camera);
    frame.playback.draw(&drawing, frame.ui.paused, frame.muted);
    frame.background = scene.background;
    return drawing.items().len;
}

comptime {
    if (@import("root") == Frame) @export(&draw, .{ .name = "drawScene" });
}
