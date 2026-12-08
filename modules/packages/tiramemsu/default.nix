# tiramemsu (https://github.com/Volland/tiramemsu): bitemporal, never-forget graph
# store on SQLite. Ships the `tm` CLI and the `tiramemsu-mcp` stdio MCP server.
# Not in nixpkgs, so it's built from source (see ./_package.nix; the pinned
# version/source hash come from ../github-distributed via nvfetcher).
#
# Only the package is installed here. Memory DBs are per project, so the MCP
# server is registered per project, not globally, e.g.
#   claude mcp add tiramemsu -- tiramemsu-mcp --db ./memory.db --text-index
{ ... }:
let
  mkTiramemsu =
    pkgs:
    pkgs.callPackage ./_package.nix {
      sources = pkgs.callPackage ../github-distributed/_sources/generated.nix { };
    };
in
{
  flake.modules.homeManager.tiramemsu =
    { pkgs, ... }:
    {
      home.packages = [ (mkTiramemsu pkgs) ];
    };

  # `nix build <base>#tiramemsu`. The module above builds from the system's own
  # pkgs, so overlays/config of the consuming machine apply there.
  perSystem =
    { inputs', ... }:
    {
      packages.tiramemsu = mkTiramemsu inputs'.nixpkgs.legacyPackages;
    };
}
