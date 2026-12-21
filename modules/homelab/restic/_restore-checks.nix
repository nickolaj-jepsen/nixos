# Each reads one backup on stdin, loads it into a scratch server under /var/tmp and fails unless
# real tables came back. They run in media-restore-verify's sandbox: no network, a throwaway user.
# Server output stays off stderr, since a failed statement can quote the data and the journal goes to Loki.
{
  lib,
  pkgs,
  postgresql,
  # Databases that must hold rows after the restore.
  databases,
  # Databases whose contents are not loaded: large, and rebuilt by themselves.
  skipped,
  preload,
  mariadb,
  kanidm,
  kanidmSettings,
}: {
  # pg_dumpall, gzipped.
  postgres = pkgs.writeShellApplication {
    name = "restore-check-postgres";
    runtimeInputs = [postgresql pkgs.coreutils pkgs.gawk pkgs.gzip];
    text = ''
      # The databases name their locale, which initdb's own C.UTF-8 does not cover.
      export LOCALE_ARCHIVE=${pkgs.glibcLocales}/lib/locale/locale-archive
      dir=$(mktemp -d /var/tmp/restore-pg.XXXXXX)
      trap 'pg_ctl -D "$dir/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$dir"' EXIT

      initdb -D "$dir/data" -U postgres --auth=trust --encoding=UTF8 --locale=C.UTF-8 --no-sync >/dev/null
      pg_ctl -D "$dir/data" -l "$dir/log" -w start >/dev/null \
        -o "-c listen_addresses= -k $dir -c shared_preload_libraries=${preload} -c fsync=off -c full_page_writes=off -c max_wal_size=2GB"
      sql() { psql -h "$dir" -U postgres -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=sqlstate "$@"; }

      # COPY data doubles its backslashes, so a line starting with \connect is always psql's. A skipped
      # database ends at the next one's heading: that one's CREATE DATABASE comes before its \connect.
      # initdb already made the postgres role. The trailer is missing when the dump was cut short.
      gzip -dc | awk -v skip=${lib.escapeShellArg (lib.concatStringsSep " " skipped)} '
        BEGIN { n = split(skip, names, " ") }
        /^\\connect / { off = 0; for (i = 1; i <= n; i++) if (index($0, names[i])) off = 1 }
        /^-- Database ".*" dump$/ { off = 0 }
        /^-- PostgreSQL database cluster dump complete/ { done = 1; off = 0 }
        /^CREATE ROLE postgres;$/ { next }
        !off { print }
        END { if (!done) { print "the dump has no end marker" > "/dev/stderr"; exit 1 } }
      ' | sql -d postgres -o /dev/null

      failed=0
      for db in ${lib.escapeShellArgs databases}; do
        filled=$(sql -d "$db" -At -c 'ANALYZE' -c "
          SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE c.relkind = 'r' AND c.reltuples > 0 AND n.nspname NOT IN ('pg_catalog', 'information_schema')") || filled=0
        echo "postgres $db: $filled tables with rows"
        [ "$filled" -gt 0 ] || failed=1
      done
      exit "$failed"
    '';
  };

  # mysqldump of one database, gzipped; $1 names it in the output.
  mariadb = pkgs.writeShellApplication {
    name = "restore-check-mariadb";
    runtimeInputs = [mariadb pkgs.coreutils pkgs.gawk pkgs.gnused pkgs.gzip];
    text = ''
      dir=$(mktemp -d /var/tmp/restore-my.XXXXXX)
      trap 'kill "''${server:-}" 2>/dev/null && wait "$server" || true; rm -rf "$dir"' EXIT

      mariadb-install-db --no-defaults --datadir="$dir/data" --auth-root-authentication-method=normal >/dev/null 2>&1
      mariadbd --no-defaults --datadir="$dir/data" --socket="$dir/sock" --skip-networking >"$dir/log" 2>&1 &
      server=$!
      sql() { mariadb --no-defaults --socket="$dir/sock" -u root -N "$@" 2>/dev/null; }
      for _ in $(seq 60); do sql -e 'SELECT 1' >/dev/null && break; sleep 1; done

      sql -e 'CREATE DATABASE restored'
      gzip -dc | awk '
        /^-- Dump completed/ { done = 1 }
        { print }
        END { if (!done) { print "the dump has no end marker" > "/dev/stderr"; exit 1 } }
      ' | sql restored
      sql -e "ANALYZE TABLE $(sql -e "SELECT group_concat(concat('\`', table_name, '\`')) FROM information_schema.tables WHERE table_schema = 'restored' AND table_type = 'BASE TABLE'")" restored >/dev/null
      filled=$(sql -e "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'restored' AND table_rows > 0")
      echo "mariadb $1: $filled tables with rows"
      [ "$filled" -gt 0 ]
    '';
  };

  # Kanidm's own online backup: a gzip that its restore only recognises by the name.
  kanidm = pkgs.writeShellApplication {
    name = "restore-check-kanidm";
    runtimeInputs = [kanidm pkgs.coreutils pkgs.gnugrep];
    text = ''
      dir=$(mktemp -d /var/tmp/restore-idm.XXXXXX)
      trap 'rm -rf "$dir"' EXIT
      cat >"$dir/backup.json.gz"
      cat >"$dir/server.toml" <<EOF
      version = "2"
      domain = "${kanidmSettings.domain}"
      origin = "${kanidmSettings.origin}"
      db_path = "$dir/kanidm.db"
      adminbindpath = "$dir/sock"
      # Required, but only read when serving.
      tls_chain = "$dir/none"
      tls_key = "$dir/none"
      EOF
      kanidmd database restore -c "$dir/server.toml" "$dir/backup.json.gz" >"$dir/log" 2>&1
      [ -s "$dir/kanidm.db" ]
      kanidmd database verify -c "$dir/server.toml" >"$dir/log" 2>&1
      grep -q 'Verification passed' "$dir/log"
      echo "kanidm: restored and verified"
    '';
  };
}
