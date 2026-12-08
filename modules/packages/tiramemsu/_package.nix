{
  lib,
  rustPlatform,
  sources, # nvfetcher output, see ../github-distributed
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "tiramemsu";
  version = lib.removePrefix "v" sources.tiramemsu.version;
  inherit (sources.tiramemsu) src;

  # Not tracked by nvfetcher; refreshed automatically by `my-nix upgrade`
  # (my-nix/scripts/build-fix-hashes.sh). The vendored-crates derivation is named
  # after pname + version, so a source bump makes nix report this hash as stale.
  cargoHash = "sha256-HIkv7br81Dh0j73Ftv9rEKb6xLFLJ17bxFfuthWTdUY=";

  # The workspace also holds Python/Node/WASM bindings and an ELPI crate that
  # needs a native libleanelpi: build only the two binaries, with their default
  # features (n3, datalog). SQLite is bundled (rusqlite), a C compiler is enough.
  cargoBuildFlags = [
    "--package"
    "tiramemsu-cli" # binary `tm`
    "--package"
    "tiramemsu-mcp" # binary `tiramemsu-mcp`
  ];

  # Keep the bundled SQLite (rusqlite "bundled"): upstream's tests and the
  # never-delete triggers / file format are validated against it. Since 26.11,
  # cargoSetupHook's cargoUseSystemLibs preConfigure hook exports
  # LIBSQLITE3_SYS_USE_PKG_CONFIG=1, which makes libsqlite3-sys take its
  # system-library branch even with `bundled` and fail with
  # `ld: library not found for -lsqlite3`.
  dontCargoUseSystemLibs = true;

  # 1,300+ tests, slow: smoke-tested in installCheckPhase instead.
  doCheck = false;

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    $out/bin/tm --help > /dev/null
    $out/bin/tm --version | grep -F "${finalAttrs.version}"
    $out/bin/tiramemsu-mcp --version | grep -F "${finalAttrs.version}"

    # Exercise the bundled SQLite through the CLI.
    $out/bin/tm create "$TMPDIR/smoke.tm"
    $out/bin/tm info "$TMPDIR/smoke.tm"

    # MCP handshake over stdio (newline-delimited JSON-RPC, one reply per request).
    printf '%s\n' \
      '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"nix-smoke","version":"0"}}}' \
      '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
      '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
      | $out/bin/tiramemsu-mcp --db "$TMPDIR/smoke.db" --text-index > "$TMPDIR/mcp-reply.jsonl"
    cut -c1-300 "$TMPDIR/mcp-reply.jsonl"
    grep -q '"serverInfo"' "$TMPDIR/mcp-reply.jsonl"
    # default features compiled in: N3 (store_rules) and Datalog (datalog_query) tools
    grep -q '"store_rules"' "$TMPDIR/mcp-reply.jsonl"
    grep -q '"datalog_query"' "$TMPDIR/mcp-reply.jsonl"

    runHook postInstallCheck
  '';

  meta = {
    description = "Bitemporal, never-forget graph store on SQLite: the tm CLI and a stdio MCP server";
    homepage = "https://github.com/Volland/tiramemsu";
    license = with lib.licenses; [
      mit
      asl20
    ]; # MIT OR Apache-2.0
    mainProgram = "tm";
    platforms = lib.platforms.darwin;
  };
})
