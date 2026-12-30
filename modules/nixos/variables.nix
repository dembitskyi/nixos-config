{ config, ... }:
{
  imports = [ ../variables.nix ];

  # Every Home Manager user starts from the system's values.
  home-manager.sharedModules = [
    (
      { lib, ... }:
      {
        imports = [ ../variables.nix ];
        variables = lib.mapAttrs (_: lib.mkDefault) {
          inherit (config.variables)
            username
            homePrefix
            homeDirectory
            hostname
            email
            fullName
            editor
            ;
        };
      }
    )
  ];
}
