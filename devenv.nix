{ pkgs, lib, ... }:

let
  common = import ./nix/dev-env.nix {
    inherit pkgs lib;
    headlessTests = pkgs.stdenv.hostPlatform.isLinux && builtins.getEnv "GITHUB_ACTIONS" == "true";
  };
in
{
  inherit (common) packages env;

  enterShell = common.shellHook;

  enterTest = ''
    test "$(zig version)" = "0.17.1"
    glslc --version
    pkg-config --exists vulkan glfw3
    zig build test
    codebook-lsp lint --unique $(git ls-files --cached --others --exclude-standard)
    zig build lint -- --max-warnings 0
  '';
}
