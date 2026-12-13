# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp==1.30.0"]
# ///
"""Run with uv run tools/test_mcp.py while one debug game is on the title screen."""

import asyncio
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


async def test_bridge():
    script = Path(__file__).with_name("mini_fever_mcp.py")
    params = StdioServerParameters(command="uv", args=["run", str(script)])
    async with stdio_client(params) as streams, ClientSession(*streams) as client:
        await client.initialize()
        tools = {
            tool.name: tool.inputSchema for tool in (await client.list_tools()).tools
        }
        assert set(tools) == {
            "get_state",
            "start",
            "pause",
            "resume",
            "add_budget",
            "mute",
            "unmute",
            "set_volume",
            "quit",
        }
        assert tools["set_volume"]["required"] == ["value"]

        async def state():
            result = await client.call_tool("get_state")
            assert not result.isError, result.content
            return result.structuredContent["state"]

        before = await state()
        assert not before["playing"], "Leave the game on the title screen"
        rejected = await client.call_tool("pause")
        assert rejected.isError and "StartGameFirst" in rejected.content[0].text
        assert (await client.call_tool("add_budget", {"amount": 10})).isError
        assert (await client.call_tool("set_volume", {"value": 101})).isError
        volume = 37 if before["volume"] != 37 else 63
        try:
            result = await client.call_tool("set_volume", {"value": volume})
            assert result.structuredContent == {"ok": "set_volume"}, result.content
            assert (await state())["volume"] == volume
        finally:
            await client.call_tool("set_volume", {"value": before["volume"]})
        assert (await state())["volume"] == before["volume"]


if __name__ == "__main__":
    asyncio.run(test_bridge())
