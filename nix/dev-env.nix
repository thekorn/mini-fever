# Dev shell setup shared by devenv.nix (`devenv shell`) and flake.nix
# (`nix develop`), so both give the same tools and environment.
{ pkgs, lib, headlessTests ? false, coverage ? !headlessTests }:

let
  linux = pkgs.stdenv.hostPlatform.isLinux;
  darwin = pkgs.stdenv.hostPlatform.isDarwin;
  # Last revision before zig-cov switched to Zig 0.18.
  zcov = pkgs.stdenv.mkDerivation ({
    name = "zig-cov-0.1.0";
    src = pkgs.fetchzip {
      url = "https://codeload.github.com/ericsssan/zcov/tar.gz/d5b606ab43b31fbf4ba88b6484be95cb03747de2";
      extension = "tar.gz";
      hash = "sha256-1btQKPw+8kZmcQOsfYldKg1wbxS3XGaiq9Ie7YMfsk0=";
    };
    nativeBuildInputs = [ pkgs.zig_0_17 ];
    installPhase = ''
      export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
      mkdir -p $out/bin $out/lib
      zig build-exe src/main.zig -lc -OReleaseSafe -femit-bin=$out/bin/zig-cov
      zig build-obj src/runtime/sancov.zig -lc -OReleaseSafe -femit-bin=$out/lib/zig-cov-rt.o
    '';
  } // lib.optionalAttrs linux {
    # The install phase already compiles both outputs.
    dontBuild = true;
  });

  # nixpkgs builds MoltenVK against its own, newer SPIRV-Cross, whose extra
  # CompilerMSL options make MoltenVK log "[MVK-BUILD-ERROR] Cereal
  # serialization ...". Build it against the revision it pins instead:
  # ExternalRevisions/SPIRV-Cross_repo_revision in the MoltenVK release.
  # Update both together when nixpkgs moves MoltenVK past 1.4.2.
  moltenvk =
    assert pkgs.moltenvk.version == "1.4.2";
    pkgs.moltenvk.override {
      spirv-cross = pkgs.spirv-cross.overrideAttrs {
        version = "0-unstable-moltenvk-1.4.2";
        src = pkgs.fetchFromGitHub {
          owner = "KhronosGroup";
          repo = "SPIRV-Cross";
          rev = "6c09849fe88c48eaed08413aa022aaa136a3a057";
          hash = "sha256-HjAVP+yMeybM8VQQO3aKmuxpvjA03EGjKUPWVQKoRuc=";
        };
      };
    };
in
{
  packages =
    with pkgs;
    [
      zig_0_17
      pkg-config # build.zig resolves vulkan and glfw3 through it
      shaderc # glslc compiles shaders/ to SPIR-V
      vulkan-headers
      vulkan-loader
      glfw
      codebook # spell checker (codebook-lsp), run by devenv test
    ]
    ++ lib.optional coverage zcov
    ++ lib.optionals (!headlessTests) [
      sdl3
      zls_0_17 # Zig language server
      vulkan-validation-layers # enabled automatically in Debug builds
      vulkan-tools # vulkaninfo
    ]
    ++ lib.optionals (linux && !headlessTests) [
      xvfb-run # headless runs: xvfb-run -a zig build run
    ]
    ++ lib.optionals darwin [ moltenvk ];

  env = if headlessTests then { } else {
    VK_LAYER_PATH = "${pkgs.vulkan-validation-layers}/share/vulkan/explicit_layer.d";
  }
  // lib.optionalAttrs linux {
    # The Nix-built loader and GLFW are not on the system library path.
    LD_LIBRARY_PATH = lib.makeLibraryPath [
      pkgs.vulkan-loader
      pkgs.glfw
      pkgs.sdl3
    ];
    # Add mesa's lavapipe (software Vulkan) next to the host's GPU drivers,
    # so GPU-less machines still get a device.
    VK_ADD_DRIVER_FILES = "${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.${pkgs.stdenv.hostPlatform.uname.processor}.json";
  }
  // lib.optionalAttrs darwin {
    VK_ICD_FILENAMES = "${moltenvk}/share/vulkan/icd.d/MoltenVK_icd.json";
  };

  # Print to stderr: `nix develop --command zls` runs this hook too, and
  # anything on stdout would corrupt the language server's protocol stream.
  shellHook = ''
    {
      echo "mini-fever dev shell: zig $(zig version), $(glslc --version | head -1)"
      echo "  zig build run    build and play"
      echo "  zig build test   run the tests"
      echo "  zig build lint   lint Zig sources with zlinter"
    } >&2
  '';
}
