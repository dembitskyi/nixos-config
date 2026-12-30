# Shell policy shared by the agents: allow by default, with the destructive
# commands named here. The sandbox is the real boundary.
{
  "*" = "allow";

  # GitHub CLI — use the GitHub MCP tools instead.
  "gh*" = "deny";

  # Privilege escalation and system/store mutation.
  "sudo *" = "deny";
  "nixos-rebuild*" = "deny";
  "nix profile*" = "deny";
  "nix-collect-garbage*" = "deny";
  "nix-env*" = "deny";
  "nix-store*" = "deny";
  "nh os boot*" = "deny";
  "nh os switch*" = "deny";
  "nh os test*" = "deny";

  # Only opencode applies allow entries.
  "nixos-rebuild list-generations*" = "allow";
  "nix profile list*" = "allow";
  "nix profile history*" = "allow";
  "nix profile diff-closures*" = "allow";
  "nix-env -q*" = "allow";
  "nix-env --query*" = "allow";
  "nix-env --list-generations*" = "allow";
  "nix-store -q*" = "allow";
  "nix-store --query*" = "allow";
  "nix-store -l*" = "allow";
  "nix-store --read-log*" = "allow";
  "nix-store --verify-path*" = "allow";
  "nix-store --print-env*" = "allow";
  "nix-store --gc --print*" = "allow";

  # Irreversible disk operations.
  "dd *" = "deny";
  "mkfs*" = "deny";
  "shred *" = "deny";

  # Destructive but occasionally needed — confirm interactively.
  "nh os build*" = "ask";
  "rm -rf /*" = "ask";
  "git push --force*" = "ask";
  "git reset --hard*" = "ask";
}
