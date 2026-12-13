{
  description = "mini-fever dev shell for nix develop; devenv.nix builds the same one";

  # The same nixpkgs devenv uses (devenv.yaml).
  inputs.nixpkgs.url = "github:cachix/devenv-nixpkgs/rolling";

  outputs =
    { nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      devShells = forAllSystems (
        pkgs:
        let
          common = import ./nix/dev-env.nix {
            inherit pkgs;
            inherit (pkgs) lib;
          };
        in
        {
          default = pkgs.mkShell {
            inherit (common) packages env shellHook;
          };
        }
      );
    };
}
