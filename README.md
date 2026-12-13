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

### Vulkan drivers

On Linux the shell adds mesa's lavapipe software driver next to your system's GPU drivers, so Vulkan works even on machines without a GPU. On a headless box, run the game under a virtual display with `xvfb-run -a zig build run`. Run `vulkaninfo --summary` to see which devices the loader finds. On macOS the shell uses MoltenVK.

Debug builds turn on the validation layers. The shell sets `VK_LAYER_PATH` so the loader can find them.
