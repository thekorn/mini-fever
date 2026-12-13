---
name: controlling-mini-fever
description: Inspects and controls a running Mini Fever game. Use for live game state, passenger counts, starting, pausing, resuming, quitting, adding budget or changing music settings.
mcpServers:
  mini-fever:
    command: uv
    args: ["run", "${AMP_SKILL_DIR}/../../../tools/mini_fever_mcp.py"]
    includeTools: [get_state, start, pause, resume, add_budget, set_volume, mute, unmute, quit]
---

Call `get_state` to inspect the local game. Each call replaces any connected Zig debug client, so wait for an active recording to finish.

If no socket exists, check that the game is running on the same machine as Amp. `zig build run` enables the socket by default unless `MINI_FEVER_DEBUG=0` is set. If multiple sockets exist, ask which game to target rather than guessing.

When `playing` is false, `start` leaves the title screen. Audio controls work on either screen. After a command, read `get_state` to confirm the change. If `add_budget` loses its reply, check the balance before retrying because each call adds 1000.

`quit` closes the game and discards the session, so call it only when the user asks to quit or close the game. After it, `get_state` reports no socket.
