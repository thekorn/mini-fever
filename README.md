# ![Mini Fever](docs/logo.svg)

Mini Fever is a small railway game built in Zig. Draw tracks across a new landscape, carry passengers and freight, and watch towns light up as deliveries arrive.

## Get started

**[Build your first railway](docs/getting-started.md)** with a step-by-step guide and screenshots from a game.

With [Nix and devenv installed](docs/development.md), run these commands from the repository root on Linux or macOS:

```sh
devenv shell
zig build run
```

## Guides

- [Gameplay, controls and freight](docs/gameplay.md)
- [Run in a browser (experimental)](docs/browser.md)
- [Development setup and Vulkan drivers](docs/development.md)
- [Hot reload](docs/development.md#hot-reload-on-linux-and-macos), [tests and coverage](docs/development.md#simulation-tests-and-coverage), [code layout](docs/development.md#code-layout)
- [Live debugging](docs/debugging.md) and [connecting an agent with MCP](docs/debugging.md#connect-an-agent-with-mcp)
- [Game engine architecture](docs/architecture.md)

## License

The [MIT License](LICENSE) covers all material in this repository owned by Markus Korn, including code, documentation, artwork, and music.

Third-party material remains subject to its own terms. The native UI uses [Atkinson Hyperlegible](https://fonts.google.com/specimen/Atkinson+Hyperlegible) by the Braille Institute of America under the [SIL Open Font License](assets/OFL.txt). See also the [skill notices](.agents/skills/NOTICE.md).
