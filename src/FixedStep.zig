//! Turns variable frame times into whole simulation steps of one fixed length, so a game
//! plays out the same at any frame rate. Both hosts own one per game and draw every frame,
//! whether or not it stepped.
const std = @import("std");
const assert = std.debug.assert;
const sim = @import("sim.zig");
const FixedStep = @This();

/// Frame time not yet simulated, always shorter than one step.
remainder_s: f64 = 0,

/// The step the tests and the scripted players also use.
pub const step_s: f64 = 1.0 / 60.0;
/// Bounds the time one frame adds, so a stall, such as a debugger break or a hidden browser
/// tab, drops the rest instead of racing to catch up. Time banked before the stall is kept.
pub const frame_s_max: f64 = 0.1;
const steps_per_frame_max = 6;
/// Frames that sum to whole steps, such as 144 frames of 1/144 second, can fall a few
/// femtoseconds short after rounding. Counting a step within a nanosecond keeps every rate on
/// the same steps, yet stays far below any real frame time.
const step_tolerance_s = 1e-9;

comptime {
    assert(step_s > 0);
    assert(frame_s_max >= step_s);
    assert(frame_s_max == steps_per_frame_max * step_s);
    assert(step_tolerance_s < step_s / 1e6);
}

/// Call only while running so a pause banks no time.
pub fn advance(fixed_step: *FixedStep, world: *sim.World, frame_s: f64) void {
    assert(std.math.isFinite(frame_s));
    assert(frame_s >= 0);
    assert(fixed_step.remainder_s >= 0);
    assert(fixed_step.remainder_s < step_s);
    var pending_s = fixed_step.remainder_s + @min(frame_s, frame_s_max);
    for (0..steps_per_frame_max) |_| {
        if (pending_s + step_tolerance_s < step_s) break;
        world.update(@floatCast(step_s));
        pending_s = @max(0, pending_s - step_s);
    }
    assert(pending_s >= 0);
    assert(pending_s < step_s);
    fixed_step.remainder_s = pending_s;
}
