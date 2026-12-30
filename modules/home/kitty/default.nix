{
  lib,
  config,
  ...
}:
{

  options = {
    mine.home.kitty.enable = lib.mkEnableOption "enable kitty term";
  };

  config = lib.mkIf config.mine.home.kitty.enable {
    programs.kitty = {
      enable = true;

      # Catppuccin Mocha to match the system Hyprland theme.
      themeFile = "Catppuccin-Mocha";

      font = {
        name = "Hack Nerd Font Mono";
        size = 12;
      };

      settings = {
        enable_audio_bell = false;
        copy_on_select = true;
        scrollback_lines = 10000;
        shell_integration = "enabled";
        linux_display_server = "wayland";
        confirm_os_window_close = 0;

        # Brighter text and blues than the theme's, for plain output such as `ls`.
        foreground = "#E8EBF8";
        color7 = "#D5DBF2";
        color15 = "#E8EBF8";
        color4 = "#93B8FD";
        color12 = "#A9C6FF";
      };
    };
  };
}
