# Development setup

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

## Hot reload on Linux and macOS

From the repository root, run:

```sh
devenv shell -- ./tools/live.sh
```

Start a game and build a line. In `src/scene.zig`, change `const coral = rgb(0xFF7961);` to `const coral = rgb(0x42D7FF);` and save. The route and trains turn blue when the terminal prints `Scene reloaded`. Space pauses the simulation if you want to compare the same frame. No need to press R: that starts a new map.

Edit **`src/scene.zig` and `src/font.zig`** for the landscape, stations, routes, trains, labels, bars and glyphs. The watcher compiles a shared library in the background. The game swaps drawing code between frames and keeps the map, line, trains, budget and camera. Try `rgb(broken)` to see a compiler error. The last working scene stays on screen if compilation or loading fails. Fix the error and save to retry. This runs native code, so an edit that compiles but panics can still crash the game.

**Restart the script for other changes**, including simulation rules, data layouts, input, camera controls, shaders, Vulkan, audio, the title and the Developer panel. The terminal warns about changes to host sources. Each replacement reads the world using the session’s original type definitions. Keep drawing code stateless and never retain frame pointers. `zig build run` still uses the built-in scene with no watcher.

## Simulation tests and coverage

The simulation tests need no GPU or display.

`devenv test` runs `zig build test` as a separate check. Both use [Karl Seguin's runner](https://gist.github.com/karlseguin/c6bea5b35e4e8d26af6f81c22cb5d76b). To run one group, try `TEST_FILTER=boarding zig build test`.

From the repository root, run:

```sh
devenv shell coverage
```

Open `coverage.html` in the repository root to see which lines the tests hit. [zcov](https://github.com/ericsssan/zcov) measures instrumented code under `src/` in the test binary. Tests live in `*_test.zig` files next to the code they cover, so the report leaves them out. It excludes the Zig standard library, compiler runtime and game code that the tests don't compile. The built-in Zig runner supplies the fuzz callbacks zcov needs. Coverage is optional: GitHub Actions runs `devenv test` without building zcov.

For a terminal summary in either development shell, run `zig-cov test --include=src/ --exclude=_test.zig --exclude=src/tests.zig`.

## End-to-end gameplay tests

With [uv](https://docs.astral.sh/uv/) and Chrome installed, run from the repository root in the development shell. Set `CHROME_PATH` if you use a different Chromium executable.

```sh
zig build web
uv run tools/test_gameplay.py
```

Playwright starts a private web server and opens the game in headless Chrome. It clicks **Start Game**, pauses, drags between towns, resumes and waits up to 45 seconds for the tab title to count a passenger delivery. It then retires and replaces the train and checks that restarting clears the line and score while keeping the game paused.

The default run connects Pine End to Millbank and needs no API key. Pass `--route pine-high` or `--route mill-high` to try the other pairs. The test fixes the map seed at 1. If station placement changes, check the opening screenshot against the station centers in `tools/test_gameplay.py`.

To try [OpenAI Decisions](https://developers.openai.com/api/docs/guides/decisions), set `OPENAI_API_KEY` in your environment and run `uv run tools/test_gameplay.py --decisions`. This sends at most two board screenshots to `gpt-6-luna`, with no retries. The first request picks a short route. The second reads the track from the delivery screenshot without seeing the first answer. A mismatch fails the visual check. The test prints token usage and a command to replay the chosen route without OpenAI.

The **Gameplay** workflow runs the fixed route on pull requests and pushes to `main`. For a paid run, configure `OPENAI_API_KEY` as a GitHub Actions secret and select the Decisions option under **Run workflow**. Find screenshots in the `gameplay` artifact or locally in `zig-out/gameplay/`.

## Vulkan drivers

On Linux the shell adds mesa's lavapipe software driver next to your system's GPU drivers, so Vulkan works even on machines without a GPU. On a headless box, run the game under a virtual display with `xvfb-run -a zig build run`. Run `vulkaninfo --summary` to see which devices the loader finds. On macOS the shell uses MoltenVK.

Debug builds turn on the validation layers. The shell sets `VK_LAYER_PATH` so the loader can find them.

## Code layout

- `src/sim.zig` holds the game rules: stations, passengers, the line, and the train. It has no graphics code.
- `src/Terrain.zig` generates the landscape shared by station placement and drawing. Use `World.init(seed)` to reproduce a map in tests.
- `src/scene.zig` turns the world into colored triangles in the signal board style.
- `src/title.zig` draws the animated title screen. `src/ui.zig` fits the design to the window and handles buttons.
- `src/font.zig` is the stroke font used for station names and the header and footer.
- `src/vk.zig` is the Vulkan 1.3 renderer (dynamic rendering, 4x MSAA). Each shape gets its own depth, so translucent glows blend once.
- `src/panel.zig` owns the Developer panel’s layout, controls and Dear ImGui lifecycle. Only this panel uses ImGui. `src/c.h` and `src/imgui_bindings.cpp` expose the C++ library and its GLFW and Vulkan backends to Zig.
- `src/main.zig` opens the GLFW window and handles input.
- `shaders/` holds the GLSL shaders, compiled to SPIR-V by `glslc` during `zig build`.
