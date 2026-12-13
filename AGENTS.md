# Agent guidance

## Development environment

Work inside the devenv shell (`devenv.nix`); it pins Zig 0.17.1 and provides Vulkan, GLFW, `glslc` and the spell checker. In Amp orbs, login shells started in the repo load it automatically. Elsewhere, prefix commands with `devenv shell --`.

## Before pushing

Always run `devenv test` and make sure it passes before every push. It checks the toolchain and spell-checks all files with codebook. Fix real typos; add correct project terms to `words` in `codebook.toml`.
