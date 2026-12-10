# tiramemsu (https://github.com/Volland/tiramemsu): bitemporal, never-forget graph
# store on SQLite. Ships the `tm` CLI and the `tiramemsu-mcp` stdio MCP server.
# Not in nixpkgs, so it's built from source (see ./_package.nix; the pinned
# version/source hash come from ../github-distributed via nvfetcher).
#
# Always installed: the package, the helper scripts of ./_scripts.nix and a git
# diff driver named `tiramemsu`:
#   tm-backup [DEST_DIR]  consistent online snapshot of the memory db (+ INFO file)
#   tm-textconv FILE      git textconv driver; turn it on per repo with
#                         `*.db diff=tiramemsu` in .gitattributes
#
# One global memory db for every project: programs.tiramemsu.dbPath (default
# ~/.local/share/tiramemsu/memory.db). With programs.tiramemsu.claudeCode.enable
# every switch registers a user-scope Claude Code MCP server for it
# (tiramemsu-mcp --db <dbPath> --text-index) and installs the usage rules as
# ~/.claude/rules/tiramemsu.md, which Claude Code loads in every project.
#
# Several processes share the file (one tiramemsu-mcp per Claude session plus
# sync scripts): SQLite WAL, 5 s busy timeout. A writer that holds the lock for
# seconds makes the others fail with "database is locked", so keep bulk writes
# short and paced (<= 5k statements per `tm import` process, >= 250 ms between).
{ ... }:
let
  mkTiramemsu =
    pkgs:
    pkgs.callPackage ./_package.nix {
      sources = pkgs.callPackage ../github-distributed/_sources/generated.nix { };
    };

  # dbPath = null: tm-backup resolves the live db when it runs.
  mkScripts =
    pkgs: tiramemsu: dbPath:
    pkgs.callPackage ./_scripts.nix { inherit tiramemsu dbPath; };
in
{
  flake.modules.homeManager.tiramemsu =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.tiramemsu;
      scripts = mkScripts pkgs cfg.package cfg.dbPath;

      name = cfg.claudeCode.name;
      claude = if cfg.claudeCode.package == null then "claude" else lib.getExe cfg.claudeCode.package;
      jq = lib.getExe pkgs.jq;
      command = lib.getExe' cfg.package "tiramemsu-mcp";
      args = [
        "--db"
        cfg.dbPath
        "--text-index"
      ];

      rules = ''
        # Shared memory (tiramemsu)

        The `${name}` MCP server is one bitemporal, never-forget memory shared by every project on this machine. Nothing is deleted: corrections keep history.

        - Write a project's own facts into the graph `urn:tiramemsu:graph:project/<git-repo-name>` (`graph: {"iri": "..."}` on `assert`; `<git-repo-name>` is the basename of the repository root). Never write into `urn:tiramemsu:graph:notes`: the notes sync script owns it.
        - Give every fact a source layer: a second `assert` with subject `{"stmt": <eid>}`, predicate `{"iri": "urn:tiramemsu:v:source"}` and the origin as a string (file path, Jira key, PR, URL or query). Set `validFrom` / `validTo` when the real-world validity is known.
        - Correct a fact with `supersede`, never by asserting a contradicting fact.
        - Run `checkpoint` (descriptive name) before a bulk change.
        - Never store secrets or credentials (tokens, passwords, keys, connection strings).
        - Answer read-only questions about AVD and tickets from the notes graph (`text_search` with `graphs: [{"iri": "urn:tiramemsu:graph:notes"}]`, or a `query` limited to that graph).
        - If a write fails with `database is locked`, retry it once after a moment; failed writes leave nothing behind.
        - Don't run bulk imports through MCP; use the `tm` CLI or the sync script.
      '';
    in
    {
      options.programs.tiramemsu = {
        package = lib.mkOption {
          type = lib.types.package;
          default = mkTiramemsu pkgs;
          description = "tiramemsu package: the `tm` CLI and the `tiramemsu-mcp` MCP server.";
        };

        dbPath = lib.mkOption {
          type = lib.types.str;
          default = "${config.xdg.dataHome}/tiramemsu/memory.db";
          description = "The one global memory database, shared by every project. Absolute path; tiramemsu creates the file, activation creates its directory.";
        };

        claudeCode = {
          enable = lib.mkEnableOption "registering the memory db as a Claude Code user-scope MCP server, plus its usage rules, on every home-manager switch";
          name = lib.mkOption {
            type = lib.types.str;
            default = "tiramemsu";
            description = "Name of the user-scope MCP server.";
          };
          package = lib.mkOption {
            type = lib.types.nullOr lib.types.package;
            default = null;
            description = "Claude Code package providing the `claude` CLI. Null = use `claude` from PATH.";
          };
        };
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = lib.hasPrefix "/" cfg.dbPath;
              message = "programs.tiramemsu.dbPath must be an absolute path (got '${cfg.dbPath}').";
            }
          ];

          home.packages = [
            cfg.package
            scripts.tm-backup
            scripts.tm-textconv
          ];

          # Turn it on per repo with `*.db diff=tiramemsu` in .gitattributes.
          programs.git.settings.diff.tiramemsu = {
            textconv = lib.getExe scripts.tm-textconv;
            binary = true;
          };
        }

        (lib.mkIf cfg.claudeCode.enable {
          # Claude keeps MCP servers in the mutable ~/.claude.json, which can't be a
          # nix symlink, so register through the CLI (same scheme as programs.dbhub).
          # Idempotent: an unchanged entry is left alone, a changed one replaced.
          home.activation.tiramemsuClaudeMcp = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
            run mkdir -p ${lib.escapeShellArg (dirOf cfg.dbPath)}
            claude_json="$HOME/.claude.json"
            want=$(${jq} -cn --arg c ${lib.escapeShellArg command} '[$c, ${builtins.toJSON args}]')
            have=$(${jq} -c --arg n ${lib.escapeShellArg name} '.mcpServers[$n] // empty | [.command, .args]' "$claude_json" 2>/dev/null || true)
            if [[ "$have" != "$want" ]]; then
              run ${claude} mcp remove --scope user ${lib.escapeShellArg name} >/dev/null 2>&1 || true
              run ${claude} mcp add-json --scope user ${lib.escapeShellArg name} ${
                lib.escapeShellArg (
                  builtins.toJSON {
                    type = "stdio";
                    inherit command args;
                  }
                )
              } || echo "warning: could not register MCP server ${name} with Claude Code" >&2
            fi
          '';

          # A user-level rule without `paths` frontmatter: loaded in every project.
          home.file.".claude/rules/tiramemsu.md".text = rules;
        })
      ];
    };

  # `nix build <base>#tiramemsu`, `#tm-backup`, `#tm-textconv`. The module above
  # builds from the system's own pkgs, so overlays/config of the consuming
  # machine apply there.
  perSystem =
    { inputs', ... }:
    let
      pkgs = inputs'.nixpkgs.legacyPackages;
      tiramemsu = mkTiramemsu pkgs;
      scripts = mkScripts pkgs tiramemsu null;
    in
    {
      packages = {
        inherit tiramemsu;
        inherit (scripts) tm-backup tm-textconv;
      };
    };
}
