# ![Mini Fever](docs/logo.svg)

## Development setup

The dev shell comes from [devenv](https://devenv.sh). It pins Zig 0.17.1 and provides the Vulkan loader, headers, validation layers and `vulkaninfo`, GLFW 3.4, SDL3 for audio, `glslc` (shaderc) and `pkg-config`, so you don't need any of them installed system-wide.

Install Nix and devenv once:

```sh
curl -fsSL https://install.determinate.systems/nix | sh -s -- install
nix profile add nixpkgs#devenv
```

Enter the shell and build:

```sh
devenv shell        # prints the Zig and glslc versions
zig version         # 0.17.1
zig build run
zig build test
zig build lint
```

`zig build lint` checks `src/` and `build.zig` with [zlinter](https://github.com/KurtWagner/zlinter). Zig builds the pinned linter from source in either shell. `devenv test` runs the same check and fails on any warning.

`devenv test` checks the shell itself: the Zig version, `glslc`, and that `pkg-config` finds `vulkan` and `glfw3`. It also spell-checks every file in the repo with [codebook](https://github.com/blopker/codebook). When it flags a correct word, add it to `words` in `codebook.toml`, or run `codebook-lsp add <word>`. Editors that speak LSP can run `codebook-lsp serve` for checks while you type.

With [direnv](https://direnv.net), run `direnv allow` once and the shell loads whenever you `cd` into the repo.

Without devenv, `nix develop` opens the same shell from `flake.nix`. Both build it from `nix/dev-env.nix`, so add tools and environment variables there.

### Hot reload on Linux and macOS

From the repository root, run:

```sh
devenv shell -- ./tools/live.sh
```

Start a game and build a line. In `src/scene.zig`, change `const coral = rgb(0xFF7961);` to `const coral = rgb(0x42D7FF);` and save. The route and trains turn blue when the terminal prints `Scene reloaded`. Space pauses the simulation if you want to compare the same frame. No need to press R: that starts a new map.

Edit **`src/scene.zig` and `src/font.zig`** for the landscape, stations, routes, trains, labels, bars and glyphs. The watcher compiles a shared library in the background. The game swaps drawing code between frames and keeps the map, line, trains, budget and camera. Try `rgb(broken)` to see a compiler error. The last working scene stays on screen if compilation or loading fails. Fix the error and save to retry. This runs native code, so an edit that compiles but panics can still crash the game.

**Restart the script for other changes**, including simulation rules, data layouts, input, camera controls, shaders, Vulkan, audio, the title and the Developer panel. The terminal warns about changes to host sources. Each replacement reads the world using the session’s original type definitions. Keep drawing code stateless and never retain frame pointers. `zig build run` still uses the built-in scene with no watcher.

### Simulation tests and coverage

`devenv test` runs `zig build test` as a separate check. Both use [Karl Seguin's runner](https://gist.github.com/karlseguin/c6bea5b35e4e8d26af6f81c22cb5d76b). To run one group, try `TEST_FILTER=boarding zig build test`.

From the repository root, run:

```sh
devenv shell coverage
```

Open `coverage.html` in the repository root to see which lines the tests hit. [zcov](https://github.com/ericsssan/zcov) measures instrumented code under `src/` in the test binary. Tests live in `*_test.zig` files next to the code they cover, so the report leaves them out. It excludes the Zig standard library, compiler runtime and game code that the tests don't compile. The built-in Zig runner supplies the fuzz callbacks zcov needs. Coverage is optional: GitHub Actions runs `devenv test` without building zcov.

For a terminal summary in either development shell, run `zig-cov test --include=src/ --exclude=_test.zig --exclude=src/tests.zig`.

### Vulkan drivers

On Linux the shell adds mesa's lavapipe software driver next to your system's GPU drivers, so Vulkan works even on machines without a GPU. On a headless box, run the game under a virtual display with `xvfb-run -a zig build run`. Run `vulkaninfo --summary` to see which devices the loader finds. On macOS the shell uses MoltenVK.

Debug builds turn on the validation layers. The shell sets `VK_LAYER_PATH` so the loader can find them.

## Playing in a browser (experimental)

From the repository root in the development shell, build the static site and serve it with Python 3:

```sh
zig build web
python3 -m http.server 8000 --bind 127.0.0.1 --directory zig-out/web
```

Open <http://127.0.0.1:8000/> and choose **Start Game**. Use HTTP because the page fetches `mini-fever.wasm`. You can also serve the contents of `zig-out/web` from any static web server. Rebuild and reload after changing the game or page.

Drag from Pine End to Highmoor or Millbank to start carrying passengers. Drag from either end to extend the route. Drag empty land to pan, scroll over the map to zoom, and press **0** to see the whole region. **T** buys a train, **F** switches the line between waiting for freight and taking only what is ready, **Space** pauses or resumes, **Shift**-dragging a line end moves it to another station, **Backspace** or a right-click on the track removes the line, and **R** starts a fresh map.

Use a desktop browser with WebAssembly, WebGL 2, a mouse and a keyboard. The Zig simulation and scene run locally in the tab. WebGL draws the same triangles as Vulkan. Reloading loses the game, and background tabs can slow or suspend play. Music, the developer panel and the debug socket are native only.

## Playing

mini fever is a small transport game: an original take on Transport Fever's networks, drawn in Mini Metro's schematic style, on our own Zig engine with a Vulkan renderer. It is drawn like a signal board after dark: a navy landscape, a glowing route, and signage-style stations.

```sh
zig build run
```

Each new game generates a landscape from elevation. You might get an inland lake district, a peninsula or a chain of islands. Rivers can join on the way to a lake or the sea, and some regions have no rivers at all. The region always measures 3840 × 2160, regardless of window size, and has 12 cities, one mine and one factory.

The starting district has three cities: Pine End, a circle; Millbank, a square; and Highmoor, a triangle. Press **0** to see the full region and extend T1 to nine more towns. A town sends passengers once the line serves it, and only toward town shapes the line reaches. Passengers wait on the small board above each city and get off at the next city matching their shape.

Try **Pine End → Ridge Mine → Bay Factory → Millbank**. Cities send workers to both workplaces. A miner takes three seconds to extract one ore. The factory needs one worker and one ore to make a crate of goods in five seconds. Watch the progress bars above the stops. A train heading toward the next destination waits for a shift already in progress if no stock is ready. Press **F** to switch the line to ready only: its trains still drop off workers and ore and load stock that is ready, but never hold for a shift. Press F again to wait for freight. The footer shows the setting and where a train is holding. When storage fills, production waits for a pickup.

The icons beside each train show its separate wagon: a person for each worker, an amber diamond for ore and a mint crate for goods. The wagon has one place for each workplace's worker and one each for ore and goods. All six passenger seats stay available.

You start with **2,000**. Track costs 1 per map unit along the bends, rounded up for each new connection. Each train costs 500. Drag onto a station to preview the price in the footer before releasing. Opening a line includes its first train. The four stops above cost at most 1,700 altogether, leaving at least 300. Removing a line gives no refund.

Each passenger or worker earns 25 on arrival. Each finished crate earns 100 at a city. Ore earns nothing on its own. If you run short, wait for deliveries, restart with R, or click **Budget +1000** in the Developer panel, even while paused.

- Drag empty map space to pan, or hold the middle mouse button and drag anywhere on the map. Scroll the wheel or swipe with two fingers on a trackpad to zoom around the pointer. Press 0 to restore the overhead view without restarting the game.
- Press the mouse on one station, drag to another, and release to open the T1 Timber line. A train starts at the station you dragged from.
- Drag from a station at either end of T1 to a station it doesn't reach yet to extend the line. Stations off the line pulse until you connect them.
- Hold Shift and drag from a station at either end of T1 to a station the line doesn't reach to move that end there. The line is redrawn from the stop before it. You pay for the new track only, and the old leg gives no refund. Riders aboard for a town the line no longer reaches get off at the next stop and give up, and the town left behind slowly dims.
- Press T to add a train to T1, up to three. A new train waits at whichever platform is furthest from the trains already running. The small train icons in the footer show how many run. At either end of the line a train waits until the one ahead has a fair share of the round trip, which keeps trains from bunching.
- Each train runs from end to end and stops at every station on the way. It drops off riders bound for that station and picks up waiting passengers headed for a stop further along its way, up to six riders. The others wait for the train coming back. Riders show as shapes on the train.
- Right-click the line or press Backspace to remove it. Passengers on board give up and wagon loads are lost. Stock at workplaces stays put.
- Press F to switch the line between waiting for freight and ready only. The footer shows the current setting.
- Space pauses, R starts a new game, and Esc quits.
- Music starts at 25% on the title screen and continues while paused. In Developer, drag Volume or click Mute music. You can adjust the volume while muted. Without an audio device the game runs silently.
- Click the arrow next to Developer to collapse or reopen the panel. The FPS counter keeps measuring frames while the game is paused.

Each passenger who arrives gives the town one point of light, and each crate of goods gives four. A lit town glows amber, and the glow widens at 30, 90, 200 and 400 points, which are levels 2 to 5. The header adds up the levels of every lit town. Beside it, in amber, it counts passengers who gave up because their station was full or their line was removed. A station's board turns amber and then coral, and a coral halo grows around the station, as it fills up. The footer says what each train is doing and how many riders it carries. A town sends more passengers with each level, from about 18 a minute at level 1 to 41 at level 5. A passenger turned away at a full board takes one point of light back, and a town that no line serves loses a point every five seconds. The window title counts delivered passengers and those who gave up.

`zig build test` runs the simulation tests, which need no GPU or display.

### Live debugging on Linux and macOS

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

### Connect an agent with MCP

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

### Code layout

- `src/sim.zig` holds the game rules: stations, passengers, the line, and the train. It has no graphics code.
- `src/terrain.zig` generates the landscape shared by station placement and drawing. Use `World.init(seed)` to reproduce a map in tests.
- `src/scene.zig` turns the world into colored triangles in the signal board style.
- `src/font.zig` is the stroke font used for station names and the header and footer.
- `src/vk.zig` is the Vulkan 1.3 renderer (dynamic rendering, 4x MSAA). Each shape gets its own depth, so translucent glows blend once.
- `src/panel.cpp` draws the developer panel with Dear ImGui and its GLFW and Vulkan backends.
- `src/main.zig` opens the GLFW window and handles input.
- `shaders/` holds the GLSL shaders, compiled to SPIR-V by `glslc` during `zig build`.
