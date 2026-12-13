# Live debugging on Linux and macOS

Run `zig build run` in the dev shell. The private debug socket is enabled by default. Only `MINI_FEVER_DEBUG=0 zig build run` disables it. Copy the path printed after `Debug socket:` into a second terminal. For example:

```sh
./zig-out/bin/mini-fever-debug /tmp/mini-fever.9lwe86/debug.sock | tee game.jsonl
```

The client prints a snapshot first, then one JSON line per change. Each event names the field, its new value and the simulation time in seconds. Watch `waiting` as passengers arrive, `stops` and `trains` as you build, and `delivered`, `missed` and `balance` as trains run. Only the game’s responses go to standard output, so the log is ready for replaying through `jq`.

The snapshot and change events include `volume` (an integer from 0 to 100) and `muted`. These commands work even on the title screen. Type one per line and press Enter:

```json
{"command":"mute"}
{"command":"set_volume","value":35}
{"command":"unmute"}
```

This restores playback at 35%. `{"command":"start"}` leaves the title screen, like the Start Game button. Once the game has started, you can also control the simulation:

```json
{"command":"pause"}
{"command":"add_budget"}
{"command":"resume"}
```

`add_budget` uses the Developer button’s fixed +1000, even while paused. `{"command":"quit"}` works on either screen. It replies, then closes the game like Esc. A reply such as `{"ok":"pause"}` confirms the command. Malformed requests or extra fields return `InvalidRequest`; unknown names return `UnknownCommand`. Ctrl+D ends the session. Reconnect with the same path to get fresh state.

The game opens no network port. It creates each socket in its own private directory (mode 0700) and removes both on exit, including Ctrl+C. Only one client controls the game at a time. A new connection replaces the previous one. The game handles at most one command per frame and disconnects clients that fill the output buffer or send more than 511 bytes before a newline.

## Connect an agent with MCP

Run `zig build run` in the dev shell. Give your MCP client access to [uv](https://docs.astral.sh/uv/) on the same machine. `uv` installs the Python MCP SDK on first use.

**Amp** discovers the `controlling-mini-fever` skill in this repository. Ask “How many passengers are waiting in my running Mini Fever game?” The skill supplies the server configuration, so you can skip the JSON below.

For other MCP clients, add this stdio server. Replace `/absolute/path/to/mini-fever` with the repository path from `pwd`.

```json
{
  "mcpServers": {
    "mini-fever": {
      "command": "uv",
      "args": ["run", "/absolute/path/to/mini-fever/tools/mini_fever_mcp.py"]
    }
  }
}
```

The bridge looks for a single private game socket owned by your user on each call. If you have multiple games or a stale socket, append `"--socket", "/tmp/mini-fever.9lwe86/debug.sock"` to `args`, using the path printed by the game you want. An explicit path changes when you restart the game. Each call replaces any connected debug client, so finish recording with the Zig client first.

Ask the agent to call `get_state`, set music to 35% with `set_volume` (`value` is an integer from 0 to 100), then read `get_state` again. `mute` and `unmute` also work on the title screen. Call `start` or click **Start Game** before using `pause`, `add_budget` (+1000) or `resume`. `quit` closes the game from either screen. Commands return the game's acknowledgement. If the connection drops, check the state before retrying a budget increase.

To check the connection from the repository root, leave one debug game on the title screen and run `uv run tools/test_mcp.py`. It checks tool discovery, errors and live state, then changes and restores the music volume.
