const std = @import("std");
const Player = @import("Player.zig");

test "the 48-second stereo loop keeps time through mute and wraps mid-buffer" {
    const player = try std.testing.allocator.create(Player);
    defer std.testing.allocator.destroy(player);
    player.* = .{};
    player.compose();
    player.target.store(25, .monotonic);
    var opening: [2048]Player.Frame = undefined;
    player.render(&opening);
    var stereo = false;
    for (opening) |sample| {
        if (@abs(sample.left - sample.right) > 0.001) stereo = true;
    }
    try std.testing.expect(stereo);

    player.target.store(0, .monotonic);
    var buffer: [1024]Player.Frame = undefined;
    player.render(&buffer);
    for (buffer[480..]) |sample| {
        try std.testing.expect(sample.left == 0 and sample.right == 0);
    }
    player.target.store(25, .monotonic);
    var remaining: usize = 48 * Player.rate - opening.len - buffer.len - 1;
    while (remaining > 0) {
        const count = @min(remaining, buffer.len);
        player.render(buffer[0..count]);
        remaining -= count;
    }
    player.render(&buffer);
    try std.testing.expect(@abs(buffer[0].left - buffer[1].left) < 0.01);
    try std.testing.expect(@abs(buffer[0].right - buffer[1].right) < 0.01);
    // Skip the initial gain ramp when comparing the two passes.
    try std.testing.expectEqualSlices(Player.Frame, opening[480..1023], buffer[481..]);
}
