# facts-load: fills the `metrics` database with totals. Runs as the user metrics, whose role can read
# a few columns of phoenix and atticd. Loads overlap by three days and update what is there, so a
# missed or repeated run changes nothing.
#
#   facts-load phoenix            model calls, tool calls, working hours, sessions, prices
#   facts-load cache              the Nix binary cache
#   facts-load media <dir>        from sonarr.sql, radarr.sql, jellyfin.db and recycle.csv in <dir>
#   facts-load claude             a machine's transcript totals, CSV on stdin
#   facts-load claude-since [h]   from when host h should send them; empty for everything
#   facts-load import <dir>       <table>.csv files saved from Phoenix before it forgot them

# sqlstate: an error message can quote the row, and the journal goes to Loki.
sql() { psql -XAtq -v ON_ERROR_STOP=1 -v VERBOSITY=sqlstate "$@"; }

# CSV on stdin into facts.$1
into() { sql -d metrics -v "table=$1" -v "import=${2:-false}" -f "$FACTS_SQL/load.sql"; }

# from <database> <query file> <since>: the query's rows as CSV
from() {
  { echo 'copy ('; cat "$2"; echo ') to stdout (format csv, header);'; } \
    | PGOPTIONS='-c default_transaction_read_only=on' sql -d "$1" -v "since=$3"
}

# since <table> <time column>: three days before the newest row, however long ago that is. The longest
# turn so far took 17 hours. An empty table gets everything Phoenix has; it keeps 30 days.
since() {
  sql -d metrics -c "select date_trunc('hour', case when count(*) = 0 then now() - interval '60 days' else least(max($2), now()) - interval '3 days' end) from facts.$1"
}

lite() { sqlite3 -safe -readonly -bail -csv -header "$1"; }

case ${1:-} in
  phoenix)
    for table in llm_call:hour tool_call:hour agent_hour:hour llm_session_day:day; do
      start=$(since "${table%:*}" "${table#*:}")
      from phoenix "$FACTS_SQL/phoenix/${table%:*}.sql" "$start" | into "${table%:*}"
    done
    from phoenix "$FACTS_SQL/phoenix/model_price.sql" "" | into model_price
    ;;

  cache)
    # Never further back: collected pieces are gone from the table, so an old day would come back smaller.
    from atticd "$FACTS_SQL/atticd/cache_day.sql" "$(date -Iseconds -d '3 days ago')" | into cache_day
    ;;

  media)
    cd "$2"
    for app in sonarr radarr; do
      # SQL text, cut down to four tables by the unit. -safe: it may fill this database and nothing else.
      # An error would print the row, so only its exit status counts.
      { echo 'BEGIN;'; cat "$app.sql"; echo 'COMMIT;'; } | sqlite3 -safe -bail "$app.db" >/dev/null 2>&1 \
        || { echo "$app: the dump does not load" >&2; exit 1; }
      rm -f "$app.sql"
      for table in media_import library_day; do
        if [ "$app" = sonarr ]; then
          cat "$FACTS_SQL/arr/$table.sql"
        else
          sed "s/'sonarr'/'radarr'/; s/EpisodeId/MovieId/g; s/EventType=5/EventType=6/; s/EpisodeFiles/MovieFiles/" "$FACTS_SQL/arr/$table.sql"
        fi | lite "$app.db" | into "$table"
      done
      rm -f "$app.db"
    done
    for table in watch_month played_day; do
      lite 'file:jellyfin.db?immutable=1' <"$FACTS_SQL/jellyfin/$table.sql" | into "$table"
    done
    into recycle_day <recycle.csv
    ;;

  claude) into claude_usage ;;

  # A day is enough: answers do not change, but a machine may have been cut off half-way through one.
  claude-since)
    if [ -n "${2:-}" ]; then
      sql -d metrics -v "host=$2" -c "select date_trunc('hour', max(hour) - interval '1 day') from facts.claude_usage where host = :'host'"
    else
      sql -d metrics -c "select date_trunc('hour', max(hour) - interval '1 day') from facts.claude_usage"
    fi
    ;;

  import)
    for table in llm_call tool_call agent_hour llm_session_day; do
      into "$table" true <"$2/$table.csv"
    done
    ;;

  *)
    echo "usage: facts-load phoenix|cache|media <dir>|claude|claude-since|import <dir>" >&2
    exit 64
    ;;
esac
