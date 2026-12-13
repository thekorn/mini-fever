{ pkgs, lib, ... }:

let
  ci = builtins.getEnv "GITHUB_ACTIONS" == "true";
  common = import ./nix/dev-env.nix {
    inherit pkgs lib;
    headlessTests = pkgs.stdenv.hostPlatform.isLinux && ci;
    coverage = !ci;
  };
in
{
  inherit (common) packages env;

  scripts.coverage = lib.mkIf (!ci) {
    exec = "zig-cov test --include=src/ --exclude=_test.zig --exclude=src/tests.zig";
  };

  enterShell = common.shellHook;

  enterTest = ''
    test "$(zig version)" = "0.17.1"
    glslc --version
    pkg-config --exists vulkan glfw3
    # zig build test only runs suites that src/tests.zig imports, so a forgotten one passes silently.
    unregistered=0
    for suite in src/*_test.zig; do
      if ! grep -qE "^ *_ = @import\(\"''${suite#src/}\"\);" src/tests.zig; then
        echo "src/tests.zig does not import $suite" >&2
        unregistered=1
      fi
    done
    test "$unregistered" = 0
    zig build test
    codebook-lsp lint --unique $(git ls-files --cached --others --exclude-standard)
    zig build lint -- --max-warnings 0
  '';
}
