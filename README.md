# nixos-config

NixOS modules, Home Manager modules, overlays and packages. A private flake
consumes them and supplies the hosts, users, secrets and hardware.

## Structure

```
modules/variables.nix   The user the modules configure (name, home, email, ...)
modules/nixos/          NixOS modules
modules/home/           Home Manager modules
overlays/               Overlays and packages
extra/flake-parts/      Flake-parts module that builds hosts from a list
patches/                Patches the overlays apply
```

## Usage

```nix
inputs.nixos-config = {
  url = "github:<owner>/nixos-config";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

```nix
{
  imports = [
    inputs.home-manager.nixosModules.home-manager
    inputs.nixos-config.nixosModules.default
  ];
  nixpkgs.overlays = [ inputs.nixos-config.overlays.default ];

  variables = {
    username = "alice";
    fullName = "Alice Example";
    email = "alice@example.org";
  };

  mine.hyprland.enable = true;

  home-manager.users.alice = {
    imports = [ inputs.nixos-config.homeModules.default ];
    mine.home.tmux.enable = true;
  };
}
```

## Rules

- Every module sits behind `mine.<name>.enable` or `mine.home.<name>.enable`;
  nothing is active until enabled.
- Nothing here names a person, a host or a network. Such values are options,
  set by the consumer: `variables.*` for the user, and per module things like
  `mine.hyprland.monitors`, `mine.hyprland.keyboard`, `mine.trilium.hostName`.
- NixOS passes `variables` on to each Home Manager user; a user can override
  them there.
- The NixOS modules expect the Home Manager NixOS module. The modules that
  read secrets take file paths, or sops-nix secrets where noted in the option.
