{ pkgs, twsPackage, ... }:

{
  home = {
    stateVersion = "23.05";
    username = "dlk";
    homeDirectory = "/home/dlk";

    # This flake tracks nixos-unstable for nixpkgs and home-manager `master`
    # (the correct pairing for an unstable channel). Around each ~biannual
    # release boundary home-manager's `release` label bumps a cycle ahead of
    # nixpkgs' (e.g. HM 26.11 vs nixpkgs 26.05pre-git in May 2026) even though
    # the two are still developed and tested together. The release check is
    # meant for setups that pin a *stable* nixpkgs and must match HM's release
    # branch; for this unstable-tracking config it only produces a false alarm
    # at the boundary, so we disable it.
    enableNixpkgsReleaseCheck = false;
  };

  # Use out-of-home cache to avoid nested filesystem mount issues
  xdg.cacheHome = "/fastcache/dlk";

  # Disable automatic systemd user service restarts during home-manager activation.
  # This prevents activation failures from services like fcitx5 that need a display.
  # Since we use UWSM for session management (which doesn't activate home-manager's
  # graphical-session.target), we start all graphical services via sway's startup
  # config in sway.nix instead.
  systemd.user.startServices = false;

  # System fontconfig in modules/fonts.nix already installs the fonts and
  # sets the defaults. Home Manager turns its own copy on because
  # useUserPackages is set, and that conf file points at the whole
  # home.packages bundle, so one slow package blocks every dotfile.
  fonts.fontconfig.enable = false;

  imports = [
    ./docker.nix
    ./helm.nix
    ./keyboard.nix
    ./scripts.nix
    ./sway.nix
    ./tmux.nix
    ./zsh.nix
  ];

  programs = {
    home-manager.enable = true;

    fzf.enable = true;

    # nix-direnv caches flake/direnv evals so `cd` into a project is
    # not a full Nix instantiate. The stock direnv nix hook from ~2023
    # does not.
    direnv = {
      enable = true;
      nix-direnv.enable = true;
    };

    # Ghostty already installs a bat syntax; without bat itself that
    # setting is inert. fd is the usual counterpart to ripgrep.
    bat.enable = true;
    fd.enable = true;

    zathura = {
      enable = true;
      extraConfig = builtins.readFile ../assets/zathura-config.txt;
      options = {
        font = "Berkeley Mono 16";
      };
    };

    # General player, and the viewer for checking frames and exports.
    # uosc is the mouse UI (timeline, menus). It fades until the cursor
    # is near it. mpris keeps Sway's playerctl media keys working.
    mpv = {
      enable = true;
      scripts = with pkgs.mpvScripts; [
        uosc
        mpris
      ];

      # Upstream "high quality" is just a sharper scaler plus HDR
      # tone-mapping tweaks. It does not deband, so an export's banding
      # stays visible.
      defaultProfiles = [ "high-quality" ];

      config = {
        hwdec = "auto-safe";

        # uosc draws seek/volume feedback and, with the border off, the
        # title bar. osc=no skips the built-in controller flashing on
        # startup before the script loads.
        osc = false;
        osd-bar = false;
        border = false;
        osd-font = "Berkeley Mono";

        # Stay on the last frame. Audio files opened from Thunar get a
        # window too. Resume on the next open; Home jumps back to 0.
        keep-open = true;
        force-window = true;
        save-position-on-quit = true;

        # Desktop launches would otherwise drop PNGs on ~/Desktop.
        # ~/screenshots is where the Print key already saves grim shots.
        screenshot-format = "png";
        screenshot-directory = "~/screenshots";
        screenshot-png-compression = 3;
        screenshot-template = "%F-%wH.%wM.%wS.%wT";

        sub-auto = "fuzzy";
        slang = "en,eng";
      };

      # Frame-step briefly unpauses. uosc's default pause icon treats
      # that as a real pause and flashes over the frame you are judging.
      scriptOpts.uosc.pause_indicator = "manual";

      # Same actions as the built-in bindings. The script-binding calls
      # are what make uosc draw the indicator after osc/osd-bar are off.
      # Clicks on the timeline and buttons are consumed by uosc and do
      # not reach these.
      extraInput = ''
        SPACE cycle pause; script-binding uosc/decide-pause-indicator
        p cycle pause; script-binding uosc/decide-pause-indicator
        MBTN_LEFT cycle pause; script-binding uosc/decide-pause-indicator
        MBTN_RIGHT script-binding uosc/menu-blurred

        RIGHT seek  5; script-binding uosc/flash-timeline
        LEFT  seek -5; script-binding uosc/flash-timeline
        UP    seek  60; script-binding uosc/flash-timeline
        DOWN  seek -60; script-binding uosc/flash-timeline
        Shift+RIGHT no-osd seek  1 exact; script-binding uosc/flash-timeline
        Shift+LEFT  no-osd seek -1 exact; script-binding uosc/flash-timeline
        Shift+UP    no-osd seek  5 exact; script-binding uosc/flash-timeline
        Shift+DOWN  no-osd seek -5 exact; script-binding uosc/flash-timeline

        m no-osd cycle mute; script-binding uosc/flash-volume
        9 no-osd add volume -2; script-binding uosc/flash-volume
        0 no-osd add volume  2; script-binding uosc/flash-volume
        WHEEL_UP   add volume  2; script-binding uosc/flash-volume
        WHEEL_DOWN add volume -2; script-binding uosc/flash-volume
        [ no-osd multiply speed 1/1.1; script-binding uosc/flash-speed
        ] no-osd multiply speed 1.1; script-binding uosc/flash-speed
        BS no-osd set speed 1.0; script-binding uosc/flash-speed
      '';
    };

    emacs = {
      enable = true;
      extraPackages = epkgs: [ epkgs.nix-mode ];
    };

    git = {
      enable = true;
      # gitFull includes git-credential-libsecret so we can keep tokens
      # in gnome-keyring instead of ~/.git-credentials.
      package = pkgs.gitFull;
      lfs.enable = true;
      signing.format = "openpgp";
      settings = {
        user = {
          name = "Daniel Klein";
          email = "othercriteria@gmail.com";
        };
        credential.helper = "libsecret";
      };
    };

    # hosts.yml stays unmanaged (login tokens).
    gh = {
      enable = true;
      settings = {
        git_protocol = "https";
        prompt = "enabled";
        prefer_editor_prompt = "disabled";
        aliases.co = "pr checkout";
      };
    };

    # Zsh aliases ls/ll/la/lt/lla to eza. The flags live on the `eza`
    # alias, which zsh expands again, so `ll` inherits them.
    eza = {
      enable = true;
      enableZshIntegration = true;
      git = true;
      extraOptions = [ "--group-directories-first" ];
    };

    ghostty = {
      enable = true;
      enableZshIntegration = true;
      installBatSyntax = true;

      settings = {
        # Font
        font-family = "Berkeley Mono";
        font-size = 16;
        font-thicken = true; # Slightly bolder for legibility over backgrounds

        # Theme: Catppuccin Mocha for a rich, modern aesthetic
        theme = "Catppuccin Mocha";

        # Window chrome: clean, minimal look
        gtk-titlebar = false;
        window-decoration = false;
        window-padding-x = 8;
        window-padding-y = 6;
        window-padding-balance = true;

        # Cursor: distinctive block cursor with smooth blinking
        cursor-style = "block";
        cursor-style-blink = true;
        cursor-color = "#f5e0dc"; # Catppuccin rosewater
        mouse-hide-while-typing = true;

        # Visual polish: subtle transparency to see wallpaper through
        background-opacity = 0.99;
        unfocused-split-opacity = 0.97;
        minimum-contrast = 1.2; # Boost for legibility with busy backgrounds

        # Splits and panes: nice visual separation
        split-divider-color = "#313244"; # Catppuccin surface0
        resize-overlay = "never";
        confirm-close-surface = false;

        # Shell integration for rich features (prompt marks, etc.)
        shell-integration = "zsh";
        shell-integration-features = "cursor,sudo,title";

        # Scrollback
        scrollback-limit = 50000;

        # Copy/paste behavior
        copy-on-select = "clipboard";
        clipboard-paste-protection = true;

        # Performance: ensure GPU rendering
        gtk-single-instance = true;

        # Links: clickable URLs
        link-url = true;

        # Bell: visual flash only, no audio
        bell-features = "no-audio";

        # Use xterm-256color for better SSH compatibility
        # (remote hosts often lack xterm-ghostty terminfo)
        term = "xterm-256color";
      };
    };
  };

  home.packages = with pkgs; [
    dive
    git-crypt
    gnupg
    ripgrep
    jq
    nvitop
    tree
    unzip
    zip

    python3
    python3Packages.virtualenv
    uv # replaces most ad-hoc virtualenv/pip workflows

    # Creative
    asunder
    blender
    gimp-with-plugins

    # Kubernetes
    argocd
    kubectl
    k9s

    # Raw CLI. `hass` in scripts.nix adds the token and server.
    home-assistant-cli

    amp-cli # Amp (ampcode.com); nixpkgs attr is still amp-cli, binary is `amp`
    claude-code
    codex

    twsPackage # Interactive Brokers TWS (provides `tws` command)

    links2
    pandoc
    texliveFull
    yt-dlp

    code-cursor
    discord
    firefox
    flightgear
    (google-chrome.override {
      commandLineArgs = "--enable-wayland-ime --wayland-text-input-version=3";
    })
    gnome-keyring # For ProtonVPN
    keepassxc
    kdePackages.ktorrent
    lutris
    maestral
    proton-vpn
    signal-desktop
    slack
    spotify
    vassal
    wine
    zoom-us
  ];
}
