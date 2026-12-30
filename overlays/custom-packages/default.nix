# keep-sorted start skip_lines=1
(final: prev: {
  browser-use = import ../pkgs/browser-use.nix { pkgs = final; };
  # Ahead of nixpkgs until it catches up. Manifest:
  # https://downloads.claude.ai/claude-code-releases/<version>/manifest.zst.json.
  claude-code =
    let
      manifest = prev.lib.importJSON ./claude-code-manifest.json;
    in
    if prev.lib.versionOlder prev.claude-code.version manifest.version then
      prev.claude-code.override { inherit manifest; }
    else
      prev.claude-code;
  # Ahead of nixpkgs until it catches up; ../pkgs/codex is nixpkgs' own package.
  codex =
    let
      pinned = final.callPackage ../pkgs/codex/package.nix { };
    in
    if prev.lib.versionOlder prev.codex.version pinned.version then pinned else prev.codex;
  # Upstream ab58143 (after 0.2.0): re-register with polkitd after it restarts.
  hyprpolkitagent =
    if prev.hyprpolkitagent.version == "0.2.0" then
      prev.hyprpolkitagent.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ../../patches/hyprpolkitagent-reregister.patch ];
      })
    else
      prev.hyprpolkitagent;
  lnav = prev.lnav.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      # Make Ctrl-C a no-op so it cannot accidentally quit lnav.
      # Use :q / :quit to exit.
      substituteInPlace src/lnav.cc \
        --replace-fail \
          '(void) signal(SIGINT, sigint);' \
          '(void) signal(SIGINT, SIG_IGN);'
    '';
  });

  pythonPackagesExtensions = (prev.pythonPackagesExtensions or [ ]) ++ [
    (_python-final: python-prev: {
      # Two plot tests fail on the current matplotlib.
      control = python-prev.control.overridePythonAttrs (old: {
        disabledTests = (old.disabledTests or [ ]) ++ [
          "test_pole_zero_subplots"
          "test_nyquist_basic"
        ];
      });
    })
  ];
})
# keep-sorted end
