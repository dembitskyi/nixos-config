# OpenCode permission rules: ordered lists in which the last match wins.
# Global rules come first, then the agent's own.
{ lib }:
let
  rule = effect: action: resource: { inherit action resource effect; };
  allow = action: rule "allow" action "*";
  deny = action: rule "deny" action "*";

  # Shell allows by default; curated-bash.nix lists the exceptions, allows last.
  shellExceptions = lib.sortOn (entry: if entry.effect == "allow" then 1 else 0) (
    lib.mapAttrsToList (pattern: effect: rule effect "shell" pattern) (
      removeAttrs (import ./curated-bash.nix) [ "*" ]
    )
  );
  shell = [ (allow "shell") ] ++ shellExceptions;

  # Secrets in .env files stay unreadable; examples remain readable.
  envReads = [
    (rule "deny" "read" "*.env")
    (rule "deny" "read" "*.env.*")
    (rule "allow" "read" "*.env.example")
  ];
  read = [ (allow "read") ] ++ envReads;

  # The edit action also covers the write and patch tools.
  edit = [
    (allow "edit")
    (rule "deny" "edit" "/nix/*")
  ];

  # Paths outside the session location that need no approval.
  externalDirectory = map (rule "allow" "external_directory") [
    "~/*"
    "/nix/*"
    "/tmp/*"
  ];

  # Actions that can touch paths outside the session location.
  fileActions = [
    "read"
    "glob"
    "grep"
    "edit"
    "shell"
  ];

  # Tools exposed directly; the rest goes through Code Mode's `execute`.
  directTools = [
    "read"
    "glob"
    "grep"
    "edit"
    "shell"
    "skill"
    "question"
    "subagent"
    "webfetch"
    "websearch"
  ];

  expand =
    action:
    if lib.hasPrefix "!" action then
      [ (deny (lib.removePrefix "!" action)) ]
    else
      {
        inherit shell read edit;
      }
      .${action} or [ (allow action) ];
in
{
  inherit
    rule
    allow
    deny
    envReads
    shellExceptions
    ;

  # Applied to every agent, built-in or custom, before its own rules.
  global =
    read
    ++ edit
    ++ shell
    ++ externalDirectory
    ++ [
      # No agent fetches URLs directly; web access goes through search or the browser.
      (deny "webfetch")
    ];

  # Deny everything, then allow `actions` (a `!` prefix denies).
  allowOnly =
    actions:
    let
      granted = lib.filter (action: !lib.hasPrefix "!" action) actions;
    in
    [ (rule "deny" "*" "*") ]
    ++ lib.optionals (lib.any (action: lib.elem action fileActions) granted) externalDirectory
    ++ lib.optional (lib.any (action: !lib.elem action directTools) granted) (allow "execute")
    ++ lib.concatMap expand actions;
}
