{
  description = "gitx - one CLI for multiple Git hosting accounts";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Only for the Home Manager module's checks; the module itself does not
    # depend on it.
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
    }:
    let
      inherit (nixpkgs) lib;
      # No x86_64-darwin: nixpkgs dropped Intel Macs in 26.11. The plain
      # gitx script still runs there on the stock bash 3.2.
      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # Only the files the checks need, so unrelated edits don't rebuild them.
      checkSrc = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./gitx
          ./src
          ./docs/gen-cli-reference
          ./docs/cli.md
          ./test
          ./.shellcheckrc
          ./.editorconfig
        ];
      };
    in
    {
      packages = forAllSystems (pkgs: rec {
        gitx = pkgs.callPackage ./nix/package.nix { };
        default = gitx;
      });

      overlays.default = final: _prev: { gitx = final.callPackage ./nix/package.nix { }; };

      apps = forAllSystems (pkgs: {
        default = {
          type = "app";
          program = lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.default;
          meta.description = "gitx";
        };
        # Home Manager's real activation in a throwaway HOME, then git push.
        e2e-home-manager = {
          type = "app";
          program = lib.getExe (import ./nix/tests/home-manager.nix { inherit pkgs self home-manager; }).app;
          meta.description = "programs.gitx end-to-end test with Home Manager's activation";
        };
      });

      # Home Manager module: programs.gitx (see docs/architecture.md).
      homeManagerModules.default = import ./nix/hm-module.nix { inherit self; };
      homeModules.default = self.homeManagerModules.default;

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [
            bashInteractive
            bats
            curl
            git-cliff
            python3
            shellcheck
            shfmt
            jq
            git
            gh
            glab
            zsh
            nixfmt
          ];
        };
      });

      checks = forAllSystems (
        pkgs:
        let
          system = pkgs.stdenv.hostPlatform.system;
        in
        {
          package = self.packages.${system}.default;

          lint =
            pkgs.runCommand "gitx-lint"
              {
                nativeBuildInputs = with pkgs; [
                  shellcheck
                  shfmt
                ];
              }
              ''
                cd ${checkSrc}
                shellcheck gitx src/build docs/gen-cli-reference test/helpers.bash test/stubs/* test/*.bats
                shfmt -d gitx src docs/gen-cli-reference test/helpers.bash test/stubs/* test/*.bats
                touch $out
              '';

          # Runs the whole suite with nixpkgs' bash 5 and GNU tools; CI runs it
          # again with stock macOS bash 3.2 and BSD tools.
          test =
            pkgs.runCommand "gitx-test"
              {
                nativeBuildInputs = with pkgs; [
                  bash
                  bats
                  coreutils
                  curl
                  findutils
                  gawk
                  gh
                  git
                  glab
                  gnugrep
                  gnused
                  jq
                  openssh
                  python3
                  zsh
                ];
              }
              ''
                cp -r ${checkSrc} source
                chmod -R u+w source
                cd source
                patchShebangs test/stubs
                export HOME=$TMPDIR/home
                mkdir -p $HOME
                export BATS_TEST_TIMEOUT=120 GITX_TEST_REAL_CLIS=1
                bats test/
                touch $out
              '';

          # programs.gitx end to end: Home Manager activation, then git push.
          home-manager = (import ./nix/tests/home-manager.nix { inherit pkgs self home-manager; }).check;

          # programs.gitx options: evaluation errors, gitx validation, rendering.
          hm-module = import ./nix/tests/hm-module.nix { inherit pkgs self home-manager; };

          nix-format = pkgs.runCommand "gitx-nix-format" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
            nixfmt --check ${./flake.nix} ${./nix/package.nix} ${./nix/hm-module.nix} ${./nix/tests/home-manager.nix} ${./nix/tests/hm-module.nix}
            touch $out
          '';
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
