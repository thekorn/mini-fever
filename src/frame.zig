//! Built into the game and also compiled on its own by tools/live.sh.
const board = @import("board.zig");
const scene = @import("scene.zig");
const sim = @import("sim.zig");

pub const Frame = struct {
    world: *const sim.World,
    camera: board.Camera,
    ui: board.Ui,
    vertices: []board.Vertex,
    background: board.Color = undefined,
};

pub fn draw(frame: *Frame) callconv(.c) usize {
    var drawing = scene.Scene{ .vertices = frame.vertices };
    drawing.drawWorld(frame.world, frame.ui, frame.camera);
    frame.background = scene.background;
    return drawing.items().len;
}

comptime {
    if (@import("root") == @This()) @export(&draw, .{ .name = "drawScene" });
}
