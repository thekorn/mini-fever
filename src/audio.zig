const c = @import("c");
const Player = @import("Player.zig");

var stream: ?*c.SDL_AudioStream = null;

pub fn init(player: *Player) bool {
    // GLFW owns the event loop, so SDL quit events would swallow SIGTERM.
    _ = c.SDL_SetHint(c.SDL_HINT_NO_SIGNAL_HANDLERS, "1");
    if (!c.SDL_InitSubSystem(c.SDL_INIT_AUDIO)) return false;
    const spec = c.SDL_AudioSpec{ .format = c.SDL_AUDIO_F32, .channels = 2, .freq = Player.rate };
    const device = c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK;
    stream = c.SDL_OpenAudioDeviceStream(device, &spec, play, player) orelse return false;
    player.compose();
    return c.SDL_ResumeAudioStreamDevice(stream);
}

pub fn deinit() void {
    if (stream) |s| c.SDL_DestroyAudioStream(s);
    c.SDL_Quit();
}

fn play(
    userdata: ?*anyopaque,
    output: ?*c.SDL_AudioStream,
    bytes: c_int,
    _: c_int,
) callconv(.c) void {
    const player: *Player = @ptrCast(@alignCast(userdata.?));
    var buffer: [512]Player.Frame = undefined;
    var remaining = @divTrunc(bytes, @sizeOf(Player.Frame));
    while (remaining > 0) {
        const count = @min(remaining, buffer.len);
        player.render(buffer[0..@intCast(count)]);
        if (!c.SDL_PutAudioStreamData(output, &buffer, count * @sizeOf(Player.Frame))) return;
        remaining -= count;
    }
}
