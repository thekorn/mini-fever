# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp==1.30.0"]
# ///
"""Local stdio bridge to Mini Fever's private debug socket."""

import argparse
import asyncio
import json
import os
import stat
from pathlib import Path

from mcp.server import Server
from mcp.server.stdio import stdio_server
from mcp.types import Tool

descriptions = {
    "get_state": "Read live simulation seconds, play and pause status, budget, stops, trains, passenger counts and audio settings.",
    "start": "Leave the title screen and start the game.",
    "pause": "Pause the simulation after Start Game.",
    "resume": "Resume the simulation after Start Game.",
    "add_budget": "Add 1000 to the budget after Start Game, even while paused.",
    "set_volume": "Set music volume in percent without changing mute status.",
    "mute": "Silence music without changing the volume setting.",
    "unmute": "Restore music at the current volume setting.",
    "quit": "Close the game window and exit, on either screen. The game does not save progress.",
}


def discover() -> Path:
    # Probing by connecting would evict another client, even on an unselected game.
    paths = []
    for directory in Path("/tmp").glob("mini-fever.??????"):
        try:
            info = directory.lstat()
            if (
                not stat.S_ISDIR(info.st_mode)
                or info.st_uid != os.getuid()
                or info.st_mode & 0o077
            ):
                continue
            path = directory / "debug.sock"
            if stat.S_ISSOCK(path.lstat().st_mode):
                paths.append(path)
        except (FileNotFoundError, PermissionError):
            continue
    if not paths:
        raise RuntimeError(
            "No game socket found. Run zig build run without MINI_FEVER_DEBUG=0."
        )
    if len(paths) > 1:
        raise RuntimeError(
            f"Multiple sockets. Pass --socket with the game's printed path: {', '.join(map(str, paths))}"
        )
    return paths[0]


async def exchange(path: Path, name: str, arguments: dict) -> dict:
    try:
        async with asyncio.timeout(5):
            reader, writer = await asyncio.open_unix_connection(path)
            try:
                if name != "get_state":
                    request = json.dumps({"command": name, **arguments})
                    writer.write(request.encode() + b"\n")
                    await writer.drain()
                while line := await reader.readline():
                    reply = json.loads(line)
                    if "error" in reply:
                        if reply["error"] == "StartGameFirst":
                            raise RuntimeError(
                                "StartGameFirst: call start or click Start Game first."
                            )
                        raise RuntimeError(f"Game rejected {name}: {reply['error']}")
                    # Each connection starts with a snapshot, before any command runs.
                    if name == "get_state" and "state" in reply:
                        return reply
                    if reply.get("ok") == name:
                        return reply
                raise ConnectionError("Game disconnected")
            finally:
                writer.close()
    except OSError as exc:
        reason = "Timed out" if isinstance(exc, TimeoutError) else str(exc)
        raise RuntimeError(
            f"{reason} at {path}. Check the debug socket. No confirmed result for {name}."
        ) from exc


async def serve(path: Path | None):
    server = Server("mini-fever")
    lock = asyncio.Lock()

    @server.list_tools()
    async def list_tools():
        tools = []
        for name, description in descriptions.items():
            properties = {}
            if name == "set_volume":
                properties["value"] = {"type": "integer", "minimum": 0, "maximum": 100}
            tools.append(
                Tool(
                    name=name,
                    description=description,
                    inputSchema={
                        "type": "object",
                        "properties": properties,
                        "required": list(properties),
                        "additionalProperties": False,
                    },
                )
            )
        return tools

    @server.call_tool()
    async def call_tool(name: str, arguments: dict):
        if name not in descriptions:
            raise ValueError(f"Unknown tool: {name}")
        # The game accepts one client at a time, even for concurrent MCP calls.
        async with lock:
            return await exchange(path or discover(), name, arguments)

    async with stdio_server() as (reader, writer):
        await server.run(reader, writer, server.create_initialization_options())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--socket", type=Path, help="Debug socket printed by the game")
    asyncio.run(serve(parser.parse_args().socket))
