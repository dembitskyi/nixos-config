{
  lib,
  config,
  pkgs,
  ...
}:
{

  options = {
    mine.home.alacritty.enable = lib.mkEnableOption "enable alacritty term";
  };

  config = lib.mkIf config.mine.home.alacritty.enable {
    programs.alacritty = {
      enable = true;

      settings = {
        env.TERM = "xterm-256color";
        terminal = {
          osc52 = "CopyPaste";
          shell = {
            program = "${pkgs.tmux}/bin/tmux";
            args = [
              "new-session"
              "-A"
              "-D"
              "-s"
              "main"
            ];
          };
        };
        font = {
          size = 12;
        };
        # Shift+Enter in the CSI u form, which tmux can pass on.
        keyboard.bindings = [
          {
            key = "Return";
            mods = "Shift";
            chars = builtins.fromJSON ''"\u001b[13;2u"'';
          }
        ];
      };
    };
  };
}
