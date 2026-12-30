{
  lib,
  config,
  pkgs,
  ncInputs,
  ...
}:
let
  cfg = config.mine.home.qutebrowser;

  # nixpkgs builds the userscripts' module path from "$propagatedBuildInputs",
  # which under structured attrs is only the first element; pass all of them.
  basePackage =
    (pkgs.qutebrowser.override {
      withPdfReader = true;
      inherit (cfg) enableWideVine;
    }).overrideAttrs
      (old: {
        postInstall =
          lib.replaceStrings [ "$out $propagatedBuildInputs" ] [ "$out \${propagatedBuildInputs[*]}" ]
            old.postInstall;
      });

  qutePackage =
    if cfg.forceXWayland then
      basePackage.overrideAttrs (old: {
        nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.makeWrapper ];
        postFixup = (old.postFixup or "") + ''
          wrapProgram $out/bin/qutebrowser --set QT_QPA_PLATFORM xcb
        '';
      })
    else
      basePackage;

  # The packaged script (with its Python modules); fuzzel picks among accounts.
  accountPicker = pkgs.writeShellScriptBin "rofi" ''
    exec ${lib.getExe pkgs.fuzzel} --dmenu --index --prompt "account: "
  '';
  keepassxc = pkgs.writeShellScript "qute-keepassxc" ''
    PATH=${lib.makeBinPath [ accountPicker ]}:$PATH
    exec ${qutePackage}/share/qutebrowser/userscripts/qute-keepassxc --key ${cfg.keepassxcKey} "$@"
  '';
in
{

  options = {
    mine.home.qutebrowser.enable = lib.mkEnableOption "enable qutebrowser";
    mine.home.qutebrowser.enableWideVine = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Build qutebrowser with Widevine, for DRM video.";
    };
    mine.home.qutebrowser.forceXWayland = lib.mkEnableOption "run qutebrowser under XWayland";
    mine.home.qutebrowser.keepassxcKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "GPG key for KeePassXC logins (,k fill, ,t TOTP, Alt-Shift-u in insert mode).";
    };
    mine.home.qutebrowser.bookmarks = lib.mkOption {
      type = lib.types.lines;
      default = ''
        https://mail.google.com/ gmail
        https://searchmysite.net/ searchmysite
      '';
      description = "Lines for qutebrowser bookmarks/urls";
    };

    mine.home.qutebrowser.searchEngines =
      with lib;
      mkOption {
        type = types.attrs;
        default = {
          DEFAULT = "https://www.google.com/search?q={}";
          duck = "https://duckduckgo.com/?q={}";
          hm = "https://home-manager-options.extranix.com/?query={}&release=master";
          nm = "https://nixos.org/manual/nix/stable/introduction.html?search={}";
          np = "https://search.nixos.org/packages?query={}";
          stack = "https://stackexchange.com/search?q={}";
          we = "https://en.wikipedia.org/wiki/{}";
          yt = "https://www.youtube.com/results?search_query={}";
          gh = "https://github.com/search?q={}&type=code";
          g = "https://www.google.com/search?q={}";
          p = "https://www.perplexity.ai/?q={}";
        };
        description = "Browser search engines.";
        readOnly = true;
      };
  };

  config = lib.mkIf cfg.enable {
    xdg.configFile."qutebrowser/bookmarks/urls".text = config.mine.home.qutebrowser.bookmarks;
    home.file.".local/share/qutebrowser/qtwebengine_dictionaries/en-US-10-1.bdic".source =
      pkgs.hunspellDictsChromium.en_US;

    home.file.".config/qutebrowser/catppuccin".source = ncInputs.catppuccin-qutebrowser;

    programs = {
      qutebrowser = {
        enable = true;
        package = qutePackage;
        searchEngines = config.mine.home.qutebrowser.searchEngines;
        loadAutoconfig = true;
        settings.spellcheck.languages = [ "en-US" ];

        extraConfig = ''
          import catppuccin

          config.load_autoconfig()

          c.url.start_pages = [ "www.google.com" ]
          c.hints.chars = "aoeuhtns"

          c.downloads.location.directory = '~/Downloads'
          c.downloads.location.prompt = True
          c.downloads.position = 'bottom'

          c.hints.radius = 6
          c.hints.padding = {"bottom": 4, "left": 4, "right": 4, "top": 4}
          c.content.headers.do_not_track = True
          c.content.headers.user_agent = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/147.0.0.0 Safari/537.36'
          c.content.headers.custom = {
            "Sec-Ch-Ua": "\"Not:A-Brand\";v=\"24\", \"Chromium\";v=\"147\"",
            "Sec-Ch-Ua-Full-Version": "147.0.7727.117",
            "Sec-Ch-Ua-Full-Version-List": "\"Not:A-Brand\";v=\"24.0.0.0\", \"Chromium\";v=\"147.0.7727.117\""
          }

          catppuccin.setup(c, "mocha", True)
          c.colors.completion.match.fg = "#a6e3a1"

          c.colors.statusbar.insert.bg = "#a40000"
          c.colors.statusbar.insert.fg = "#ffffff"
          c.colors.statusbar.command.bg = "#a40000"
          c.colors.statusbar.command.fg = "#ffffff"
          c.colors.statusbar.caret.bg = "#a40000"
          c.colors.statusbar.caret.fg = "#ffffff"
          c.colors.statusbar.passthrough.bg = "#a40000"
          c.colors.statusbar.passthrough.fg = "#ffffff"

          c.colors.tabs.selected.odd.bg = "#a40000"
          c.colors.tabs.selected.odd.fg = "#ffffff"
          c.colors.tabs.selected.even.bg = "#a40000"
          c.colors.tabs.selected.even.fg = "#ffffff"
        ''
        + lib.optionalString (cfg.keepassxcKey != null) ''

          config.bind(',k', 'spawn --userscript ${keepassxc}')
          config.bind(',t', 'spawn --userscript ${keepassxc} --totp')
          config.bind('<Alt-Shift-u>', 'spawn --userscript ${keepassxc}', mode='insert')
        '';
      };
    };
  };
}
