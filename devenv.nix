{ pkgs, lib, ... }:

let
  linux = pkgs.stdenv.isLinux;
  darwin = pkgs.stdenv.isDarwin;
in
{
  languages.zig = {
    enable = true;
    package = pkgs.zig_0_17;
  };

  packages =
    with pkgs;
    [
      pkg-config # build.zig resolves vulkan and glfw3 through it
      shaderc # glslc compiles shaders/ to SPIR-V
      vulkan-headers
      vulkan-loader
      vulkan-validation-layers # enabled automatically in Debug builds
      vulkan-tools # vulkaninfo
      glfw
      codebook # spell checker (codebook-lsp), run by devenv test
    ]
    ++ lib.optionals linux [
      xvfb-run # headless runs: xvfb-run -a zig build run
    ]
    ++ lib.optionals darwin [ moltenvk ];

  env = {
    VK_LAYER_PATH = "${pkgs.vulkan-validation-layers}/share/vulkan/explicit_layer.d";
  }
  // lib.optionalAttrs linux {
    # The Nix-built loader and GLFW are not on the system library path.
    LD_LIBRARY_PATH = lib.makeLibraryPath [
      pkgs.vulkan-loader
      pkgs.glfw
    ];
    # Add mesa's lavapipe (software Vulkan) next to the host's GPU drivers,
    # so GPU-less machines still get a device.
    VK_ADD_DRIVER_FILES = "${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.${pkgs.stdenv.hostPlatform.uname.processor}.json";
  }
  // lib.optionalAttrs darwin {
    VK_ICD_FILENAMES = "${pkgs.moltenvk}/share/vulkan/icd.d/MoltenVK_icd.json";
  };

  enterShell = ''
    echo "mini-fever dev shell: zig $(zig version), $(glslc --version | head -1)"
    echo "  zig build run    build and play"
    echo "  zig build test   run the tests"
  '';

  enterTest = ''
    test "$(zig version)" = "0.17.1"
    glslc --version
    pkg-config --exists vulkan glfw3
    codebook-lsp lint --unique $(git ls-files --cached --others --exclude-standard)
  '';
}
