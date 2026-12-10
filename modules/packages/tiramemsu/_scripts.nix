# Helper scripts shipped with the tiramemsu module (see ./default.nix).
#   tm-backup    consistent online snapshot of the memory db, plus an INFO file
#   tm-textconv  git textconv driver: every fact of a tiramemsu db as text
{
  lib,
  writeShellApplication,
  coreutils,
  sqlite,
  tiramemsu,
  # Live db that tm-backup snapshots. null: resolved when the script runs, from
  # XDG_DATA_HOME or ~/.local/share (what `nix build .#tm-backup` gets).
  dbPath ? null,
}:
let
  defaultDb =
    if dbPath == null then
      ''"''${XDG_DATA_HOME:-$HOME/.local/share}/tiramemsu/memory.db"''
    else
      lib.escapeShellArg dbPath;
in
{
  tm-backup = writeShellApplication {
    name = "tm-backup";
    runtimeInputs = [
      coreutils
      sqlite
      tiramemsu
    ];
    text = ''
      # usage: tm-backup [DEST_DIR]   (default DEST_DIR: $TIRAMEMSU_BACKUP_DIR)
      # Writes DEST_DIR/memory.db (consistent online snapshot through the SQLite
      # backup API) and DEST_DIR/INFO. Only reads the live db, never commits.
      # TIRAMEMSU_DB overrides the db to snapshot.
      db="''${TIRAMEMSU_DB:-}"
      if [[ -z "$db" ]]; then
        db=${defaultDb}
      fi
      dest_dir="''${1:-''${TIRAMEMSU_BACKUP_DIR:-}}"
      if [[ -z "$dest_dir" ]]; then
        echo "tm-backup: no destination: pass DEST_DIR or set TIRAMEMSU_BACKUP_DIR" >&2
        exit 2
      fi
      case "$dest_dir" in
        *"'"* | *$'\n'*)
          echo "tm-backup: DEST_DIR must not contain single quotes or newlines" >&2
          exit 2
          ;;
      esac
      if [[ ! -f "$db" ]]; then
        echo "tm-backup: database not found: $db" >&2
        exit 1
      fi

      mkdir -p -- "$dest_dir"
      dest="$dest_dir/memory.db"
      tmp="$dest.tmp"
      infotmp="$dest_dir/INFO.tmp"
      cleanup() {
        rm -f -- "$tmp" "$tmp-wal" "$tmp-shm" "$infotmp"
      }
      trap cleanup EXIT
      cleanup

      sqlite3 "$db" ".backup '$tmp'"
      check="$(sqlite3 "$tmp" "PRAGMA quick_check;")"
      if [[ "$check" != "ok" ]]; then
        echo "tm-backup: snapshot failed quick_check: $check" >&2
        exit 1
      fi
      if ! info="$(tm info "$tmp" 2>&1)"; then
        echo "tm-backup: tm info failed on the snapshot: $info" >&2
        exit 1
      fi

      rm -f -- "$dest-wal" "$dest-shm"
      mv -f -- "$tmp" "$dest"
      {
        echo "tm: $(tm --version)"
        echo "snapshot (UTC): $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo
        echo "$info"
      } > "$infotmp"
      mv -f -- "$infotmp" "$dest_dir/INFO"
      echo "tm-backup: wrote $dest"
    '';
  };

  tm-textconv = writeShellApplication {
    name = "tm-textconv";
    runtimeInputs = [
      coreutils
      tiramemsu
    ];
    text = ''
      # usage: tm-textconv FILE
      # git textconv driver: prints every statement of the tiramemsu db FILE,
      # history included, as RDF 1.2 statement-graph N-Triples. `tm` opens files
      # read-write and fails in a read-only directory, so it works on a private
      # copy and FILE itself is never touched.
      if [[ $# -ne 1 ]]; then
        echo "usage: tm-textconv FILE" >&2
        exit 2
      fi
      if [[ ! -f "$1" ]]; then
        echo "tm-textconv: not a file: $1" >&2
        exit 1
      fi
      work="$(mktemp -d "''${TMPDIR:-/tmp}/tm-textconv.XXXXXX")"
      cleanup() {
        rm -f -- "$work/db" "$work/db-wal" "$work/db-shm"
        rmdir -- "$work"
      }
      trap cleanup EXIT
      cp -- "$1" "$work/db"
      tm export "$work/db" --format sg-nt12 --history
    '';
  };
}
