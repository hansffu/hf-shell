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

      # Fallback icon themes, appended to the UI's XDG_DATA_DIRS by the
      # backend (src/supervisor.rs), as the AGS wrapper did: generic icons
      # (application-x-executable) and hicolor's index for app icons.
      fallbackDataDirs = lib.makeSearchPath "share" [
        pkgs.adwaita-icon-theme
        pkgs.hicolor-icon-theme
      ];

      # Runtime tools of scripts/screen-toolkit (screenshots, analysis,
      # recording, notifications).
      screenToolkitDeps = with pkgs; [
        coreutils
        gawk
        gnused
        util-linux # setpriv: the recorder dies with the script
        grim
        slurp
        satty
        hyprpicker
        imagemagick
        tesseract
        zbar
        curl
        jq
        wl-clipboard
        wl-screenrec
        ffmpeg
        gifski
        zenity
        libnotify
        xdg-utils
      ];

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
              ./scripts
            ];
          };
          cargoLock.lockFile = ./Cargo.lock;

          # Baked-in defaults; HF_SHELL_QUICKSHELL / HF_SHELL_QML_DIR override
          # them at runtime. No wrapper script, so the process tree stays
          # hf-shell → quickshell.
          env.HF_SHELL_DEFAULT_QUICKSHELL = lib.getExe quickshell;
          # PipeWire's CLI tools for device profiles (services/audio_devices.rs):
          # niri's PATH may not have them. HF_SHELL_PW_DUMP/_CLI override.
          env.HF_SHELL_DEFAULT_PW_DUMP = "${pkgs.pipewire}/bin/pw-dump";
          env.HF_SHELL_DEFAULT_PW_CLI = "${pkgs.pipewire}/bin/pw-cli";
          env.HF_SHELL_FALLBACK_DATA_DIRS = fallbackDataDirs;
          preBuild = ''
            export HF_SHELL_DEFAULT_QML_DIR="$out/share/hf-shell/qml"
          '';

          nativeBuildInputs = [ pkgs.makeWrapper ];

          # The screen toolkit sits next to the QML (qml/services/ScreenToolkit.qml
          # finds it at ../scripts/screen-toolkit), with its tools on its PATH.
          # niri itself comes from the session's PATH.
          postInstall = ''
            mkdir -p $out/share/hf-shell/scripts
            cp -r qml $out/share/hf-shell/qml
            install -m755 scripts/screen-toolkit $out/share/hf-shell/scripts/screen-toolkit
            patchShebangs $out/share/hf-shell/scripts
            wrapProgram $out/share/hf-shell/scripts/screen-toolkit \
              --prefix PATH : ${lib.makeBinPath screenToolkitDeps}
          '';

          meta = {
            description = cargoToml.package.description;
            mainProgram = "hf-shell";
            platforms = lib.platforms.linux;
          };
        };

      # Hermetic fontconfig for the e2e scripts (tests/e2e/lib.sh): only
      # DejaVu, with fontconfig's own alias rules from the store (sans-serif
      # -> DejaVu Sans, ...). Must not include /etc/fonts: hosts differ and
      # sandboxes have none, which made screenshots fall back to a serif font.
      e2eFontsConf = pkgs.writeText "hf-shell-e2e-fonts.conf" ''
        <?xml version="1.0"?>
        <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
        <fontconfig>
          <dir>${pkgs.dejavu_fonts}</dir>
          <cachedir prefix="xdg">fontconfig</cachedir>
          <include ignore_missing="no">${pkgs.fontconfig.out}/etc/fonts/conf.d</include>
        </fontconfig>
      '';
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
          shellcheck # tests/e2e/*.sh

          # Headless e2e (tests/e2e/headless.sh, shot.sh): the real backend +
          # Quickshell UI in headless sway. No display, GPU, D-Bus or session,
          # so it runs in sandboxed agent shells.
          sway-unwrapped # the wrapped sway insists on a D-Bus session
          swaybg
          grim
          imagemagick # snapshots; inspect/measure them (magick)
          procps
          jq
          fontconfig # fc-match: font hermeticity check
          wtype # synthetic keyboard input (virtual-keyboard protocol)
          # Synthetic pointer input: wayvnc keeps a virtual pointer alive per
          # VNC client and tests/e2e/vnc-click.py (stdlib RFB client) clicks
          # through it. One-shot tools (wlrctl) destroy their pointer before
          # the client has bound wl_pointer.
          wayvnc
          # vnc-click.py, fake-niri.py (stdlib), and python-dbusmock: mocked
          # system services (NetworkManager, …) on a private bus for the
          # Quickshell D-Bus integrations.
          (python3.withPackages (ps: [ ps.python-dbusmock ]))
          dbus # dbus-daemon for the private bus
          # A private PipeWire graph (null sinks/sources) for
          # Quickshell.Services.Pipewire; WirePlumber picks the defaults.
          pipewire
          wireplumber
          git
        ];
        RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
        HF_SHELL_QUICKSHELL = lib.getExe quickshell;
        # Baked into `cargo build`s, as in the package.
        HF_SHELL_FALLBACK_DATA_DIRS = fallbackDataDirs;
        # Applied by tests/e2e/lib.sh inside the e2e session only, so
        # `cargo run` keeps the GPU and host fonts.
        HF_E2E_EGL_VENDOR = "${pkgs.mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
        HF_E2E_FONTCONFIG_FILE = "${e2eFontsConf}";
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
