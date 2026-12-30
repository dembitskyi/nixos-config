# The user these modules configure. Imported by both the NixOS and the
# Home Manager module sets; NixOS hands its values on to Home Manager.
{ lib, config, ... }:
let
  inherit (lib) mkOption types;
in
{
  options.variables = {
    username = mkOption {
      type = types.str;
      description = "Primary user account name.";
    };

    homePrefix = mkOption {
      type = types.str;
      default = "home";
      description = "Directory holding home directories, without slashes.";
    };

    homeDirectory = mkOption {
      type = types.str;
      default = "/${config.variables.homePrefix}/${config.variables.username}";
      defaultText = lib.literalExpression ''"/''${homePrefix}/''${username}"'';
      description = "Home directory of the primary user.";
    };

    hostname = mkOption {
      type = types.str;
      default = "nixos";
      description = "System hostname.";
    };

    initialHashedPassword = mkOption {
      type = types.str;
      default = "";
      description = "Initial hashed password for the primary user.";
    };

    email = mkOption {
      type = types.str;
      default = "";
      description = "User email address.";
    };

    fullName = mkOption {
      type = types.str;
      default = "";
      description = "Full display name.";
    };

    editor = mkOption {
      type = types.str;
      default = "nvim";
      description = "Default text editor.";
    };
  };
}
