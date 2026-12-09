#!/usr/bin/env bash
# Checks a restored database against a backup made by db-backup.sh: every app table must
# exist, every table must have the same number of rows as in the backup, and the scheduled
# cron jobs must be there. Only reads from the database.
#
# Usage: PGURL='postgresql://...' scripts/backup/db-verify.sh <backup-dir>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

[ $# -eq 1 ] || die "usage: PGURL=... $0 <backup-dir>"
[ -n "${PGURL:-}" ] || die "PGURL is not set"
export PGURL
dir=$(cd "$1" && pwd)
server_num=$(sed -n 's/^server_version_num=//p' "$dir/manifest.txt")
client_image="postgres:$(( ${server_num:-170000} / 10000 ))"
q() { pg "$client_image" "$dir" psql -X -q -At -v ON_ERROR_STOP=1 -d "$PGURL" \
  -c 'SET default_transaction_read_only = on' "$@" </dev/null; }

log "Checking tables and row counts"
failed=0
missing=$(q -c "
  SELECT t FROM unnest(string_to_array(\$\$$(cat "$dir/tables.txt")\$\$, E'\n')) t
   WHERE t <> '' AND to_regclass(format('%I.%I', split_part(t, '.', 1), split_part(t, '.', 2))) IS NULL")
if [ -n "$missing" ]; then
  while read -r t; do log "MISSING table: $t"; done <<<"$missing"
  failed=1
fi

# One query that counts the rows of every table in row_counts.txt.
count_sql=$(awk -F'\t' 'NF == 2 { split($1, p, ".");
  printf "%sSELECT %s AS t, %s AS expected, count(*) AS got FROM \"%s\".\"%s\"\n",
         (NR > 1 ? "UNION ALL " : ""), "'"'"'" $1 "'"'"'", $2, p[1], p[2] }' "$dir/row_counts.txt")
checked=$(grep -c . "$dir/row_counts.txt" || true)
if [ "$checked" -gt 0 ]; then
  wrong=$(q -F $'\t' -c "SELECT t, got, expected FROM ($count_sql) c WHERE got <> expected") \
    || { log "Could not count rows (is a table missing?)"; wrong="error"; }
  if [ -n "$wrong" ]; then
    while IFS=$'\t' read -r t got expected; do
      log "WRONG row count: $t has ${got:-?} rows, backup has ${expected:-?}"
    done <<<"$wrong"
    failed=1
  fi
fi

if [ "$(q -c "SELECT coalesce(jobname, '(unnamed) ' || schedule) FROM cron.job ORDER BY 1")" != "$(cat "$dir/cron_jobs.txt")" ]; then
  log "Scheduled cron jobs differ from the backup"
  failed=1
fi

[ "$failed" = 0 ] || die "The database does not match the backup (see above)"
log "OK: all $(grep -c . "$dir/tables.txt" || true) app tables are there, row counts match for $checked tables, $(grep -c . "$dir/cron_jobs.txt" || true) cron jobs found"
