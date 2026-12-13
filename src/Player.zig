//! The main thread sets the target volume. Only the audio thread advances playback.
const std = @import("std");
const Player = @This();

pub const rate = 24000;
const beat = rate * 3 / 4; // 80 beats per minute
pub const Frame = extern struct { left: f32, right: f32 };

score: [64 * beat]Frame = undefined,
target: std.atomic.Value(c_int) = .init(0),
cursor: usize = 0,
gain: f32 = 0,

pub fn compose(self: *Player) void {
    @memset(&self.score, .{ .left = 0, .right = 0 });
    // Slow, staggered strings under paired signal chimes. Pitches are MIDI notes.
    const chords = [_][4]u8{
        .{ 38, 57, 61, 66 }, .{ 45, 56, 59, 64 }, .{ 47, 54, 57, 62 }, .{ 43, 50, 59, 64 },
        .{ 42, 52, 57, 61 }, .{ 47, 54, 62, 66 }, .{ 43, 55, 59, 62 }, .{ 45, 52, 59, 62 },
    };
    const melody = [_][3]u8{
        .{ 69, 76, 73 }, .{ 71, 0, 69 }, .{ 66, 69, 74 }, .{ 71, 0, 0 },
        .{ 64, 69, 73 }, .{ 74, 78, 0 }, .{ 76, 74, 71 }, .{ 69, 0, 64 },
    };
    const offsets = [_]usize{ 0, 3, 9 }; // half beats
    const pans = [_]f32{ 0, -0.3, 0, 0.3 };
    for (chords, melody, 0..) |chord, bells, bar| {
        const start = bar * 8 * beat;
        for (chord, pans, 0..) |key, pan, v| {
            const level: f32 = if (v == 0) 0.12 else 0.065;
            self.note(start + v * beat / 3, key, 12 * beat, level, pan, .strings);
        }
        for (bells, offsets, 0..) |key, offset, n| {
            if (key == 0) continue;
            const at = start + offset * beat / 2;
            const pan: f32 = if (n == 1) 0.22 else -0.22;
            self.note(at, key, 5 * beat, 0.105, pan, .bell);
            self.note(at + 3 * beat / 4, key, 5 * beat, 0.027, -pan, .bell);
        }
    }
}

const Voice = enum { strings, bell };

fn note(
    self: *Player,
    start: usize,
    key: u8,
    length: usize,
    level: f32,
    pan: f32,
    voice: Voice,
) void {
    const pitch: f64 = @floatFromInt(key);
    const step = std.math.tau * 440 * @exp2((pitch - 69) / 12) / rate;
    for (0..length) |i| {
        const phase = step * @as(f64, @floatFromInt(i));
        const elapsed: f32 = @floatFromInt(i);
        const t = elapsed / @as(f32, @floatFromInt(length));
        const envelope = switch (voice) {
            .bell => blk: {
                const decay = (1 - t) * (1 - t);
                break :blk @min(1, elapsed / 600) * decay * decay;
            },
            .strings => blk: {
                const swell = @sin(std.math.pi * t);
                break :blk swell * swell;
            },
        };
        const tone: f32 = @floatCast(@sin(phase) + switch (voice) {
            .bell => 0.24 * @sin(phase * 2.01),
            .strings => 0.32 * @sin(phase * 1.003),
        });
        // Wrap the final chord's release into the beginning of the loop.
        const frame = &self.score[(start + i) % self.score.len];
        frame.left += level * envelope * tone * (1 - pan);
        frame.right += level * envelope * tone * (1 + pan);
    }
}

pub fn render(self: *Player, frames: []Frame) void {
    const target = @as(f32, @floatFromInt(self.target.load(.monotonic))) / 100;
    const step = 1.0 / @as(f32, rate / 50); // 20 ms for a full-scale change
    for (frames) |*frame| {
        self.gain += std.math.clamp(target - self.gain, -step, step);
        const sample = self.score[self.cursor];
        self.cursor = (self.cursor + 1) % self.score.len;
        frame.* = .{ .left = sample.left * self.gain, .right = sample.right * self.gain };
    }
}
