{
  lib,
  config,
  pkgs,
  ncInputs,
  ...
}:
let
  scripts = ./scripts;

  # The pinned release, fetched the way nixpkgs does, so it comes from the cache.
  hyprlandPackage = pkgs.hyprland.overrideAttrs {
    src = pkgs.fetchFromGitHub {
      owner = "hyprwm";
      repo = "hyprland";
      inherit (ncInputs.hyprland) rev;
      hash = ncInputs.hyprland.narHash;
    };
  };
  hyprlandPortalPackage = pkgs.xdg-desktop-portal-hyprland;
  userHome = config.variables.homeDirectory;

  tools = pkgs.stdenv.mkDerivation {
    name = "hyprland-tools";
    src = scripts;
    dontBuild = true;
    installPhase = ''
      mkdir -p $out/sbin
      cp -r $src/ClipManager.sh $out/sbin/
    '';
  };

  cfg = config.mine.hyprland;

  # Sends the selected text to an OpenCode agent and puts the answer on the clipboard.
  textRefiner =
    if cfg.textRefiner.enable then
      pkgs.writeShellScript "clip-text-refiner" ''
        export OPENCODE_URL=${lib.escapeShellArg cfg.textRefiner.url}
        export OPENCODE_AGENT=${lib.escapeShellArg cfg.textRefiner.agent}
        export PASSWORD_FILE=${lib.escapeShellArg cfg.textRefiner.passwordFile}
        exec ${./scripts/clip-text-refiner}
      ''
    else
      null;

  commonSettings = import ./settings.nix {
    inherit
      lib
      tools
      cfg
      textRefiner
      ;
  };

  lua = lib.generators.toLua { };
  startHook = {
    _args = [
      "hyprland.start"
      (lib.generators.mkLuaInline (
        "function()\n"
        + lib.concatMapStrings (
          app:
          "  hl.exec_cmd(${lua app.command}"
          + lib.optionalString (app.workspace != null) ", ${lua { inherit (app) workspace; }}"
          + ")\n"
        ) config.mine.hyprland.autostart
        + "end"
      ))
    ];
  };
in
{
  options = {
    mine.hyprland.enable = lib.mkEnableOption "enable hyprland";
    mine.hyprland.autostart = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            command = lib.mkOption {
              type = lib.types.str;
              description = "Shell command run when Hyprland starts.";
            };
            workspace = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "1 silent";
              description = "Workspace rule for the windows it opens.";
            };
          };
        }
      );
      default = [ ];
      description = "Commands Hyprland runs at start, in order.";
    };
    mine.hyprland.textConsoles = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "tty3"
        "tty4"
      ];
      description = "Virtual terminals that always run a text login, as a fallback when the graphical session fails; other VTs get none (tty1 is the greeter, the session takes tty2).";
    };
    mine.hyprland.keyboard = {
      layout = lib.mkOption {
        type = lib.types.str;
        default = "us";
        example = "us,de";
        description = "Keyboard layouts, comma separated.";
      };
      options = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "grp:alt_shift_toggle";
        description = "XKB options, comma separated.";
      };
    };
    mine.hyprland.monitors = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
      default = [ ];
      example = [
        {
          output = "DP-1";
          mode = "3840x2160@60";
          position = "0x0";
          scale = "2";
        }
      ];
      description = "Hyprland monitor rules, added after the rule that takes any monitor at its preferred mode.";
    };
    mine.hyprland.workspaceRules = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
      default = [ ];
      example = [
        {
          workspace = "1";
          monitor = "DP-1";
          default = true;
        }
      ];
      description = "Hyprland workspace rules.";
    };
    mine.hyprland.textRefiner = {
      enable = lib.mkEnableOption "Ctrl+Super+C: rewrite the selected text with an OpenCode agent";
      url = lib.mkOption {
        type = lib.types.str;
        default = "http://127.0.0.1:4097";
        description = "OpenCode server to ask.";
      };
      agent = lib.mkOption {
        type = lib.types.str;
        default = "refine";
        description = "OpenCode agent that rewrites the text.";
      };
      passwordFile = lib.mkOption {
        type = lib.types.str;
        description = "File with the OpenCode server password.";
      };
    };
    mine.hyprland.mainOutput = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              example = "HDMI-A-1";
              description = "Connector name (`ls /sys/class/drm`).";
            };
            mode = lib.mkOption {
              type = lib.types.str;
              example = "3840x2160@60";
              description = "Mode, matching the Hyprland monitor line.";
            };
            scale = lib.mkOption {
              type = lib.types.ints.positive;
              default = 1;
              description = "Integer scale, matching the Hyprland monitor line.";
            };
          };
        }
      );
      default = null;
      description = "The main monitor, matching its Hyprland monitor line: used by the SDDM greeter (Weston) and to lay out the lock screen; null keeps the defaults.";
    };
    mine.hyprland.noctalia.avatar = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Picture of the user for the control center and the lock screen.";
    };
    mine.hyprland.noctalia.location = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "Lisbon, Portugal";
      description = "Place the weather is shown for; null turns the weather off.";
    };
    mine.hyprland.noctalia.pinnedTrayApps = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Tray items kept on the bar instead of in the drawer.";
    };
    mine.hyprland.noctalia.extraPlugins = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      description = "Extra Noctalia plugins, plugin id (author/name) -> plugin directory; each is installed and enabled.";
    };
    mine.hyprland.noctalia.extraBarWidgets = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Widget instance name.";
            };
            settings = lib.mkOption {
              type = lib.types.attrsOf lib.types.anything;
              description = "The `[widget.<name>]` table, including its `type`.";
            };
          };
        }
      );
      default = [ ];
      description = "Extra Noctalia bar widgets, in order, added to the bar's end section after the keyboard layout.";
    };
    mine.hyprland.noctalia.lockCards = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Lock-screen widget name.";
            };
            type = lib.mkOption {
              type = lib.types.str;
              description = "Widget type, e.g. a plugin's `author/plugin:entry`.";
            };
            width = lib.mkOption {
              type = lib.types.number;
              description = "Natural width in logical px.";
            };
            height = lib.mkOption {
              type = lib.types.number;
              description = "Natural height in logical px.";
            };
            settings = lib.mkOption {
              type = lib.types.attrsOf lib.types.anything;
              default = { };
              description = "The widget's settings.";
            };
          };
        }
      );
      default = [ ];
      description = "Lock-screen cards, top to bottom, stacked directly above the login box.";
    };
    mine.hyprland.package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "Resolved Hyprland package used by the system and Home Manager configuration.";
    };
  };

  imports = [
    ./themes/Catppuccin
    ./programs/greetd
    ./programs/noctalia
    ./programs/fuzzel
  ];

  config = lib.mkIf config.mine.hyprland.enable {
    mine.hyprland.package = hyprlandPackage;

    mine.hyprland.autostart = [
      { command = "nm-applet --indicator"; }
      { command = "systemctl --user start hyprpolkitagent"; }
      { command = "${lib.getExe' pkgs.wl-clipboard "wl-paste"} --type text --watch cliphist store"; }
      { command = "${lib.getExe' pkgs.wl-clipboard "wl-paste"} --type image --watch cliphist store"; }
      { command = "cliphist wipe"; }
    ];

    systemd.targets.getty.wants = map (tty: "getty@${tty}.service") config.mine.hyprland.textConsoles;
    # No on-demand gettys, so the session always lands on the first free VT after the greeter's.
    services.logind.settings.Login = {
      NAutoVTs = 0;
      ReserveVT = 0;
    };
    environment.systemPackages = with pkgs; [
      (import ./scripts/launcher.nix { inherit lib pkgs; })

      eog
      nautilus
      feh
      gnome-disk-utility
      popsicle
      ubootTools
      meld
      gnome-calculator
      file-roller
      gedit
      qalculate-gtk
    ];

    # The setcap wrapper leaks cap_sys_nice to the whole session, which breaks
    # portal file dialogs. Without it Hyprland only loses SCHED_RR.
    security.wrappers.Hyprland.enable = false;

    # xdg-document-portal needs fusermount3.
    programs.fuse.enable = true;

    # GLib can't find Alacritty for Terminal=true apps (nvim.desktop) on its own.
    xdg.terminal-exec = {
      enable = true;
      settings.default = [ "Alacritty.desktop" ];
    };

    # Removable media shows up under ~/mnt.
    systemd.tmpfiles.rules = [
      "L+ ${userHome}/mnt - - - - /run/media/${config.variables.username}"
    ];

    # Nautilus needs it for admin://, trash and network places.
    services.gvfs.enable = true;

    services.displayManager.defaultSession = "hyprland-uwsm";
    programs.hyprland = {
      enable = true;
      withUWSM = true;
      package = hyprlandPackage;
      portalPackage = hyprlandPortalPackage;
    };
    programs.uwsm.waylandCompositors.hyprland = {
      prettyName = "Hyprland";
      comment = "Hyprland compositor managed by UWSM";
      binPath = "/run/current-system/sw/bin/start-hyprland";
    };

    home-manager.users.${config.variables.username} = {

      # No tray: the bar provides no tray.target.
      services.udiskie = {
        enable = true;
        automount = true;
        notify = true;
        tray = "never";
      };

      xdg = {
        userDirs = {
          enable = true;
          createDirectories = true;
          desktop = "${userHome}/Desktop";
          documents = "${userHome}/Documents";
          download = "${userHome}/Downloads";
          music = "${userHome}/Music";
          pictures = "${userHome}/Pictures";
          publicShare = "${userHome}/Public";
          templates = "${userHome}/Templates";
          videos = "${userHome}/Videos";
        };

        desktopEntries.hyprpicker = {
          name = "hyprpicker";
          genericName = "Color picker";
          comment = "Launch it. Click. That's it.";
          exec = "bash -c \"sleep 1 && hyprpicker -a\"";
          terminal = false;
          icon = "utilities-terminal";
          type = "Application";
          categories = [ "Utility" ];
        };
        portal = {
          enable = true;
          extraPortals = with pkgs; [
            xdg-desktop-portal-gtk
          ];
          xdgOpenUsePortal = true;
          config.hyprland = {
            default = [
              "hyprland"
              "gtk"
            ];
            "org.freedesktop.impl.portal.OpenURI" = "gtk";
            "org.freedesktop.impl.portal.FileChooser" = "gtk";
            "org.freedesktop.impl.portal.Print" = "gtk";
          };
        };
        mimeApps =
          let
            file-manager = [ "org.gnome.Nautilus.desktop" ];
            browser = [ "firefox.desktop" ];
            text-editor = [ "nvim.desktop" ];
            pdf = [ "okularApplication_pdf.desktop" ];
            image = [ "org.gnome.eog.desktop" ];
            mail = [ "thunderbird.desktop" ];
            playback = [ "umpv.desktop" ];
            archive = [ "org.gnome.FileRoller.desktop" ];
          in
          rec {
            enable = true;
            associations.added = defaultApplications;
            defaultApplications = {
              "text/html" = browser;
              "x-scheme-handler/http" = browser;
              "x-scheme-handler/https" = browser;
              "x-scheme-handler/ftp" = browser;
              "x-scheme-handler/chrome" = browser;
              "x-scheme-handler/about" = browser;
              "x-scheme-handler/unknown" = browser;
              "application/x-extension-htm" = browser;
              "application/x-extension-html" = browser;
              "application/x-extension-shtml" = browser;
              "application/xhtml+xml" = browser;
              "application/x-extension-xhtml" = browser;
              "application/x-extension-xht" = browser;
              "x-scheme-handler/miru" = [ "miru.desktop" ];
              "inode/directory" = file-manager;
              "x-scheme-handler/mailto" = mail;
              "application/pdf" = pdf;
              "application/json" = text-editor;
              "application/zip" = archive;
              "application/x-tar" = archive;
              "application/gzip" = archive;
              "application/x-bzip2" = archive;
              "application/x-xz" = archive;
              "text/plain" = text-editor;
              "text/csv" = text-editor;
              "image/png" = image;
              "image/webp" = image;
              "image/jpeg" = image;
              "image/jpg" = image;
              "video/mp4" = playback;
              "video/x-matroska" = playback;
              "video/avi" = playback;
            };
          };
      };

      home.packages = with pkgs; [
        kazam
        slurp
        grim
        awww
        hyprpicker
        cliphist
        wf-recorder
        grimblast
        swappy
        libnotify
        brightnessctl
        networkmanagerapplet
        pamixer
        pavucontrol
        playerctl
        waybar
        wtype
        wl-clipboard
        #wl-freeze
        xdotool
        yad
        wev
        blueman
        hyprpolkitagent
        hyprsysteminfo
        papirus-icon-theme
      ];

      wayland.windowManager.hyprland = {
        enable = true;
        configType = "lua";
        # Curves before the animations that use them; env and monitors before the rest.
        importantPrefixes = [
          "env"
          "curve"
          "config"
          "monitor"
        ];
        package = hyprlandPackage;
        portalPackage = hyprlandPortalPackage;
        plugins = [ ];
        systemd = {
          enable = false;
          variables = [ "--all" ];
        };
        settings = commonSettings // {
          on = startHook;
        };
      };

    };
  };
}
