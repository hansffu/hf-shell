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

      # Headless e2e tools: the real backend + Quickshell UI in headless sway.
      # Need no display, GPU, D-Bus or session, so they run in sandboxed agent
      # shells. See tests/e2e/.
      #   hf-shell-e2e   behavioural checks (pass/fail)
      #   hf-shell-shot  screenshots for visual inspection
      # Hermetic fontconfig for the e2e tools: only DejaVu, with fontconfig's
      # own alias rules from the store (sans-serif -> DejaVu Sans, ...). Must
      # not include /etc/fonts: hosts differ and sandboxes have none, which
      # made screenshots fall back to a serif font.
      e2eFontsConf = pkgs.writeText "hf-shell-e2e-fonts.conf" ''
        <?xml version="1.0"?>
        <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
        <fontconfig>
          <dir>${pkgs.dejavu_fonts}</dir>
          <cachedir prefix="xdg">fontconfig</cachedir>
          <include ignore_missing="no">${pkgs.fontconfig.out}/etc/fonts/conf.d</include>
        </fontconfig>
      '';

      e2eTool =
        name: script:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = with pkgs; [
            sway-unwrapped # the wrapped sway insists on a D-Bus session
            swaybg
            grim
            imagemagick
            procps
            coreutils
            gawk
            jq
            fontconfig # fc-match: font hermeticity check
            gnugrep
            gnused
            git
            wtype # synthetic keyboard input (virtual-keyboard protocol)
            # Synthetic pointer input: wayvnc keeps a virtual pointer alive
            # per VNC client and tests/e2e/vnc-click.py (stdlib RFB client)
            # clicks through it. One-shot tools (wlrctl) destroy their
            # pointer before the client has bound wl_pointer.
            wayvnc
            python3Minimal
          ];
          runtimeEnv = {
            # Software OpenGL (llvmpipe) from the Nix store: sandboxes have no
            # /run/opengl-driver and no /dev/dri.
            __EGL_VENDOR_LIBRARY_FILENAMES = "${pkgs.mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
            LIBGL_ALWAYS_SOFTWARE = "1";
            GALLIUM_DRIVER = "llvmpipe";
            # Pinned fonts so screenshots are reproducible on any host.
            FONTCONFIG_FILE = "${e2eFontsConf}";
            # Used by `--bin`-less runs (cargo build), which have no baked-in path.
            HF_SHELL_QUICKSHELL = lib.getExe quickshell;
            HF_E2E_FIXTURES = "${./tests/e2e/fixtures}";
            HF_E2E_VNC_CLICK = "${./tests/e2e/vnc-click.py}";
          };
          text = builtins.readFile ./tests/e2e/lib.sh + builtins.readFile script;
        };
      hf-shell-e2e = e2eTool "hf-shell-e2e" ./tests/e2e/headless.sh;
      hf-shell-shot = e2eTool "hf-shell-shot" ./tests/e2e/shot.sh;
    in
    {
      packages.${system} = {
        default = hf-shell;
        inherit hf-shell hf-shell-e2e hf-shell-shot;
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
          imagemagick # inspect/measure e2e screenshots (magick)
          wtype # e2e: synthetic keyboard input in headless sway
          wayvnc # e2e: persistent virtual pointer in headless sway
          python3Minimal # e2e: tests/e2e/vnc-click.py
          hf-shell-e2e # headless behavioural test
          hf-shell-shot # headless screenshots for visual inspection
        ];
        RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
        HF_SHELL_QUICKSHELL = lib.getExe quickshell;
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
