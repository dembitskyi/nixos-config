# AI web search that drives the running AI browser.
{
  writeShellApplication,
  python3,
}:
writeShellApplication {
  name = "ai-search";
  runtimeInputs = [ (python3.withPackages (ps: [ ps.playwright ])) ];
  text = ''
    exec python3 ${./scripts/ai-search.py} "$@"
  '';
}
