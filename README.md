# mini-fever

## Development setup

The dev shell comes from [devenv](https://devenv.sh). It pins Zig 0.17.1 and provides the Vulkan loader, headers, validation layers and `vulkaninfo`, GLFW 3.4, `glslc` (shaderc) and `pkg-config`, so you don't need any of them installed system-wide.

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
```

`devenv test` checks the shell itself: the Zig version, `glslc`, and that `pkg-config` finds `vulkan` and `glfw3`. It also spell-checks every file in the repo with [codebook](https://github.com/blopker/codebook). When it flags a correct word, add it to `words` in `codebook.toml`, or run `codebook-lsp add <word>`. Editors that speak LSP can run `codebook-lsp serve` for checks while you type.

With [direnv](https://direnv.net), run `direnv allow` once and the shell loads whenever you `cd` into the repo.

Without devenv, `nix develop` opens the same shell from `flake.nix`. Both build it from `nix/dev-env.nix`, so add tools and environment variables there.

### Simulation tests and coverage

`devenv test` runs `zig build test` as a separate check. Both use [Karl Seguin's runner](https://gist.github.com/karlseguin/c6bea5b35e4e8d26af6f81c22cb5d76b). To run one group, try `TEST_FILTER=boarding zig build test`.

Both shells include [zcov](https://github.com/ericsssan/zcov). Coverage uses the built-in Zig runner for the same tests because it supplies the required fuzz callbacks. Use `--include=src/` to keep the Zig standard library and compiler runtime out of the totals.

```sh
zig-cov test --include=src/
zig-cov test --include=src/ --format=html --output=coverage.html
```

### Vulkan drivers

On Linux the shell adds mesa's lavapipe software driver next to your system's GPU drivers, so Vulkan works even on machines without a GPU. On a headless box, run the game under a virtual display with `xvfb-run -a zig build run`. Run `vulkaninfo --summary` to see which devices the loader finds. On macOS the shell uses MoltenVK.

Debug builds turn on the validation layers. The shell sets `VK_LAYER_PATH` so the loader can find them.

## Playing

mini-fever is a small transport game: an original take on Transport Fever's networks, drawn in Mini Metro's schematic style, on our own Zig engine with a Vulkan renderer.

```sh
zig build run
```

The map has two stations, a circle and a square. Passengers appear at each station as small shapes and want to travel to the station with that shape.

- Press the mouse on one station, drag to the other, and release to build a line. A train starts at the station you dragged from.
- The train stops at each end, drops off riders bound for that station, picks up to six waiting passengers, and drives to the other end.
- Right-click the line or press Backspace to remove it. Passengers on board give up.
- Space pauses, R starts a new game, and Esc quits.

The big number at the top left counts delivered passengers. The grey number under it counts passengers who gave up, because their station was full or their line was removed. A red halo grows around a station as it fills up. Passengers arrive faster as time goes on. The window title shows both counts too.

`zig build test` runs the simulation tests, which need no GPU or display.

### Code layout

- `src/sim.zig` holds the game rules: stations, passengers, the line, and the train. It has no graphics code.
- `src/scene.zig` turns the world into colored triangles.
- `src/vk.zig` is the Vulkan 1.3 renderer (dynamic rendering, 4x MSAA, one draw per frame).
- `src/main.zig` opens the GLFW window and handles input.
- `shaders/` holds the GLSL shaders, compiled to SPIR-V by `glslc` during `zig build`.
