# ![Mini Fever](docs/logo.svg)

Mini Fever is a small railway game built in Zig. Draw tracks across a new landscape, carry passengers and freight, and watch towns light up as deliveries arrive.

## Get started

With [Nix and devenv installed](docs/development.md), run these commands from the repository root on Linux or macOS:

```sh
devenv shell
zig build run
```

Choose **Start Game**, then drag from **Pine End** to **Millbank** to launch your first train. Drag from either end to extend the line. Press **0** to see the whole region or **Space** to pause.

## Guides

- [Gameplay, controls and freight](docs/gameplay.md)
- [Run in a browser (experimental)](docs/browser.md)
- [Development setup and Vulkan drivers](docs/development.md)
- [Hot reload](docs/development.md#hot-reload-on-linux-and-macos), [tests and coverage](docs/development.md#simulation-tests-and-coverage), [code layout](docs/development.md#code-layout)
- [Live debugging](docs/debugging.md) and [connecting an agent with MCP](docs/debugging.md#connect-an-agent-with-mcp)
- [Game engine architecture](docs/architecture.md)
