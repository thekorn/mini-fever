//! Ordered native input. GLFW callbacks record each button and command key edge with the
//! pointer position and Shift state it happened with, so a frame that polls after a whole
//! gesture or shortcut still sees it as the player made it.
const std = @import("std");
const assert = std.debug.assert;
const sim = @import("sim.zig");

pub const Button = enum { left, right, middle };
pub const Command = enum { remove_line, pause, restart, train, fit, next_line };

pub const Event = union(enum) {
    /// Drops every gesture and held button: the window lost focus, or the queue lost events.
    cancel,
    button: ButtonEdge,
    /// A command key went down. Commands ignore releases, so the queue omits them.
    command: CommandPress,
};

pub const ButtonEdge = struct {
    button: Button,
    down: bool,
    /// Window coordinates of the latest motion before the edge.
    position: sim.Vec2,
    shift: bool,
};

pub const CommandPress = struct {
    command: Command,
    shift: bool,
};

/// Events between two frames, oldest first. A frame takes everything it needs at once, so a
/// few gestures fill only a handful of slots.
pub const event_count_max = 64;

pub const Queue = struct {
    events: [event_count_max]Event = undefined,
    head: u32 = 0,
    count: u32 = 0,
    /// Window coordinates of the latest motion GLFW delivered, in event order. On X11,
    /// glfwGetCursorPos asks the server for the current position instead.
    pointer: sim.Vec2 = .{ 0, 0 },

    comptime {
        // The last slot is kept for the cancel that marks an overflow.
        assert(event_count_max >= 2);
        assert(std.math.isPowerOfTwo(event_count_max));
    }

    /// Records `event` after everything already queued. Once only one slot is left, it takes
    /// a cancel instead, and newer events are dropped until a frame takes the queue: a dropped
    /// release must not leave a press waiting to complete at a later, unrelated position.
    pub fn push(queue: *Queue, event: Event) void {
        assert(queue.count <= event_count_max);
        if (queue.count < event_count_max - 1) {
            queue.append(event);
        } else if (queue.count == event_count_max - 1) {
            queue.append(.cancel);
        } else {
            assert(queue.at(queue.count - 1) == .cancel);
        }
    }

    pub fn pop(queue: *Queue) ?Event {
        if (queue.count == 0) return null;
        const event = queue.at(0);
        queue.head = (queue.head + 1) % event_count_max;
        queue.count -= 1;
        return event;
    }

    /// Moves every queued event into `target`, oldest first.
    pub fn take(queue: *Queue, target: *[event_count_max]Event) []Event {
        const count = queue.count;
        for (target[0..count], 0..) |*event, index| event.* = queue.at(@intCast(index));
        queue.clear();
        return target[0..count];
    }

    pub fn clear(queue: *Queue) void {
        queue.head = 0;
        queue.count = 0;
    }

    fn append(queue: *Queue, event: Event) void {
        assert(queue.count < event_count_max);
        queue.events[(queue.head + queue.count) % event_count_max] = event;
        queue.count += 1;
    }

    fn at(queue: *const Queue, index: u32) Event {
        assert(index < queue.count);
        return queue.events[(queue.head + index) % event_count_max];
    }
};
