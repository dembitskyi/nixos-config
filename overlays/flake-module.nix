{
  inputs,
  ...
}:
{
  flake.overlays = {
    custom-packages = import ./custom-packages;

    # Pins playwright-mcp so its MCP tool surface can't drift on nixpkgs bumps.
    playwright-mcp-pin = _final: prev: {
      playwright-mcp =
        inputs.nixpkgs-playwright-mcp.legacyPackages.${prev.stdenv.hostPlatform.system}.playwright-mcp;
    };

    # opencode from the pinned upstream flake, with plugin patches for the TUI.
    opencode-pin =
      _final: prev:
      let
        system = prev.stdenv.hostPlatform.system;
        upstream = inputs.opencode.packages.${system};
        # Upstream's node_modules hashes can be stale; recheck on each tag bump.
        nodeModulesHash =
          {
            aarch64-linux = "sha256-kMJT+JS4PHtnV42JpjNrNETRMwcJhG7f2U4n7jb0Nyc=";
            x86_64-linux = "sha256-DnYqeOBQPbAoC2X6xAHTzvKLSrX3ns3y6Asi9fpJAu8=";
          }
          .${system} or null;
        opencode =
          if nodeModulesHash == null then
            upstream.opencode
          else
            upstream.opencode.override {
              node_modules = upstream.opencode.node_modules.override { hash = nodeModulesHash; };
            };
      in
      {
        opencode = opencode.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ../patches/opencode-plugin-model-set.diff
            ../patches/opencode-plugin-form-location.diff
          ];
          # The nix bun (1.4.2) lacks two `ws` exports that build.ts re-exports; drop with bun >= 1.4.4.
          postPatch = (old.postPatch or "") + ''
            substituteInPlace packages/cli/script/build.ts \
              --replace-fail \
                'export { createWebSocketStream, extension, Receiver, Sender, subprotocol, WebSocket, WebSocketServer } from "ws"' \
                'export { createWebSocketStream, Receiver, Sender, WebSocket, WebSocketServer } from "ws"'
          '';
        });
      };

    default = inputs.nixpkgs.lib.composeManyExtensions [
      inputs.self.overlays.opencode-pin
      inputs.self.overlays.custom-packages
      inputs.self.overlays.playwright-mcp-pin
    ];
  };
}
