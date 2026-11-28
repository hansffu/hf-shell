{
  description = "hf-shell: a Niri desktop shell (Quickshell UI, Rust backend)";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      inherit (pkgs) lib;

      cargoToml = lib.importTOML ./Cargo.toml;
      quickshell = pkgs.quickshell;

      hf-shell =
        assert lib.assertMsg (lib.versionAtLeast quickshell.version "0.3.0")
          "hf-shell needs quickshell >= 0.3.0 (found ${quickshell.version})";
        pkgs.rustPlatform.buildRustPackage {
          pname = "hf-shell";
          inherit (cargoToml.package) version;

          src = lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [
              ./Cargo.toml
              ./Cargo.lock
              ./src
              ./qml
            ];
          };
          cargoLock.lockFile = ./Cargo.lock;

          # Baked-in defaults; HF_SHELL_QUICKSHELL / HF_SHELL_QML_DIR override
          # them at runtime. No wrapper script, so the process tree stays
          # hf-shell → quickshell.
          env.HF_SHELL_DEFAULT_QUICKSHELL = lib.getExe quickshell;
          preBuild = ''
            export HF_SHELL_DEFAULT_QML_DIR="$out/share/hf-shell/qml"
          '';

          postInstall = ''
            mkdir -p $out/share/hf-shell
            cp -r qml $out/share/hf-shell/qml
          '';

          meta = {
            description = cargoToml.package.description;
            mainProgram = "hf-shell";
            platforms = lib.platforms.linux;
          };
        };
    in
    {
      packages.${system} = {
        default = hf-shell;
        inherit hf-shell;
      };

      # The package build runs `cargo test`.
      checks.${system}.default = hf-shell;

      devShells.${system}.default = pkgs.mkShell {
        inputsFrom = [ hf-shell ];
        packages = with pkgs; [
          cargo
          rustc
          clippy
          rustfmt
          rust-analyzer
          quickshell
          kdePackages.qtdeclarative # qmlls, qmllint, qmlformat
        ];
        RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
        HF_SHELL_QUICKSHELL = lib.getExe quickshell;
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
