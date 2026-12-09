#!/usr/bin/env bash
# Takes a full backup of the database in $BACKUP_DATABASE_URL and writes it to <out-dir>.
# It only READS from the database: pg_dump runs in a read-only transaction and every other
# query here is a SELECT in a session set to read-only.
#
# Usage: BACKUP_DATABASE_URL='postgresql://...' scripts/backup/db-backup.sh <out-dir>
#
# Files written to <out-dir> (see docs/BACKUP.md for how to restore them):
#   roles.sql           custom database roles (Supabase's own roles are left commented out)
#   schema.sql          app schemas (public, legacy_attempt, ...): tables, views, functions,
#                       triggers, RLS policies, grants, extensions
#   extras.sql          app objects that sit on Supabase-managed tables: triggers on auth.users
#                       and RLS policies on storage tables, and the scheduled cron jobs
#   data.sql            every row: app tables, auth users + identities, storage bucket and
#                       file records
#   managed_schema.sql  structure of Supabase's own auth + storage schemas, used only by the
#                       test restore (a new Supabase project already has them)
#   cron_jobs.txt       names of the scheduled cron jobs
#   tables.txt          every app table that a restore must bring back
#   row_counts.txt      number of rows per table inside data.sql
#   manifest.txt        date, server version and pg_dump version
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

[ $# -eq 1 ] || die "usage: $0 <out-dir>"
[ -n "${BACKUP_DATABASE_URL:-}" ] || die "BACKUP_DATABASE_URL is not set"
mkdir -p "$1"
out=$(cd "$1" && pwd)
export PGURL=$BACKUP_DATABASE_URL

# Read-only psql against the source database.
ro_psql() { pg "$client_image" "$out" psql -X -q -At -v ON_ERROR_STOP=1 -d "$PGURL" \
  -c 'SET default_transaction_read_only = on' "$@"; }

# 1. Versions: pg_dump must be the same version as the server, or newer.
client_image=${PG_CLIENT_IMAGE:-postgres:17}
log "Checking database version"
server_num=$(pg "$client_image" "$out" psql -X -At -d "$PGURL" -c 'SHOW server_version_num') \
  || die "Could not connect to the database. Check BACKUP_DATABASE_URL (use the Session pooler string, see docs/BACKUP.md)."
server_major=$((server_num / 10000))
client_major=${client_image##*:}
if [[ "$client_major" =~ ^[0-9]+$ ]] && (( server_major > client_major )); then
  client_image="postgres:$server_major"
fi
dump_version=$(pg "$client_image" "$out" pg_dump --version)
dump_num=$(sed -E 's/^pg_dump \(PostgreSQL\) ([0-9]+)\.([0-9]+).*/\1 \2/' <<<"$dump_version" | awk '{print $1*10000+$2}')
server_version=$(ro_psql -c 'SHOW server_version')
log "Server: PostgreSQL $server_version ($server_num). Client: $dump_version ($dump_num)"
(( dump_num >= server_num )) || die "pg_dump $dump_num is older than the database $server_num"

data_tables=()
for t in $DATA_EXCLUDED_TABLES; do data_tables+=("--exclude-table=$t"); done
mapfile -t schema_flags < <(expand_flags --exclude-schema "$INTERNAL_SCHEMAS")
mapfile -t data_flags < <(expand_flags --exclude-schema "$DATA_EXCLUDED_SCHEMAS")
internal_regex="^($(sed 's/\*/.*/g' <<<"$INTERNAL_SCHEMAS"))\$"

# 2. Roles
log "Dumping roles"
pg "$client_image" "$out" pg_dumpall -d "$PGURL" --roles-only --no-role-passwords \
    --quote-all-identifiers --no-comments \
  | sed -E 's/^\\(un)?restrict .*$/-- &/' \
  | sed -E "s/^CREATE ROLE \"($RESERVED_ROLES)\"/-- &/" \
  | sed -E "s/^ALTER ROLE \"($RESERVED_ROLES)\"/-- &/" \
  | sed -E 's/ (NOSUPERUSER|NOREPLICATION)//g' \
  | sed -E "s/^GRANT \".*\" TO \"($RESERVED_ROLES)\"/-- &/" \
  > "$out/roles.sql"

# 3. App schemas (same filters as `supabase db dump`, so it restores into a Supabase project)
log "Dumping schema"
pg "$client_image" "$out" pg_dump -d "$PGURL" --schema-only --quote-all-identifiers "${schema_flags[@]}" \
  | sed -E 's/^\\(un)?restrict .*$/-- &/' \
  | sed -E 's/^CREATE SCHEMA "/CREATE SCHEMA IF NOT EXISTS "/' \
  | sed -E 's/^CREATE PUBLICATION "supabase_realtime/-- &/' \
  | sed -E 's/^CREATE EVENT TRIGGER /-- &/' \
  | sed -E 's/^         WHEN TAG IN /-- &/' \
  | sed -E 's/^   EXECUTE FUNCTION /-- &/' \
  | sed -E 's/^ALTER EVENT TRIGGER /-- &/' \
  | sed -E 's/^ALTER PUBLICATION "supabase_realtime_/-- &/' \
  | sed -E 's/^ALTER FOREIGN DATA WRAPPER (.+) OWNER TO /-- &/' \
  | sed -E 's/^ALTER DEFAULT PRIVILEGES FOR ROLE "supabase_admin"/-- &/' \
  | sed -E 's/^GRANT ALL ON FOREIGN DATA WRAPPER (.+) TO "postgres" WITH GRANT OPTION/-- &/' \
  | LC_ALL=C sed -E "s/^GRANT (.+) ON [A-Z ]+ \"($INTERNAL_SCHEMAS)\"[. ]/-- &/" \
  | LC_ALL=C sed -E "s/^REVOKE (.+) ON [A-Z ]+ \"($INTERNAL_SCHEMAS)\"[. ]/-- &/" \
  | sed -E 's/^COMMENT ON EXTENSION (.+)/-- &/' \
  | sed -E 's/^CREATE POLICY "cron_job_/-- &/' \
  | sed -E 's/^ALTER TABLE "cron"/-- &/' \
  | sed -E 's/^SET transaction_timeout = 0;/-- &/' \
  > "$out/schema.sql"

# 4. App objects on Supabase-managed tables (triggers on auth.users, storage RLS policies).
#    pg_dump skips them because the auth and storage schemas are left out above.
log "Dumping triggers and policies on auth/storage tables"
{
  echo "-- App triggers and RLS policies on Supabase-managed tables (auth, storage)."
  echo "-- Generated $(date -u +%FT%TZ). Safe to run more than once."
  ro_psql -c "SET search_path = ''" -c "
    SELECT replace(pg_get_triggerdef(t.oid), 'CREATE TRIGGER', 'CREATE OR REPLACE TRIGGER') || ';'
      FROM pg_trigger t
      JOIN pg_class c ON c.oid = t.tgrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_proc p ON p.oid = t.tgfoid
      JOIN pg_namespace pn ON pn.oid = p.pronamespace
     WHERE NOT t.tgisinternal
       AND n.nspname IN ('auth', 'storage')
       AND pn.nspname !~ '$internal_regex'
     ORDER BY 1;" -c "
    SELECT format(E'DROP POLICY IF EXISTS %I ON %I.%I;\nCREATE POLICY %I ON %I.%I AS %s FOR %s TO %s%s%s;',
             policyname, schemaname, tablename, policyname, schemaname, tablename, permissive, cmd,
             (SELECT string_agg(CASE WHEN r = 'public' THEN 'public' ELSE quote_ident(r) END, ', ')
                FROM unnest(roles) r),
             CASE WHEN qual IS NOT NULL THEN ' USING (' || qual || ')' ELSE '' END,
             CASE WHEN with_check IS NOT NULL THEN ' WITH CHECK (' || with_check || ')' ELSE '' END)
      FROM pg_policies
     WHERE schemaname IN ('auth', 'storage')
     ORDER BY schemaname, tablename, policyname;"
  echo "-- Scheduled jobs (pg_cron). cron.schedule() replaces a job with the same name."
  ro_psql -c "
    SELECT CASE WHEN jobname IS NULL THEN format('SELECT cron.schedule(%L, %L);', schedule, command)
                ELSE format('SELECT cron.schedule(%L, %L, %L);', jobname, schedule, command) END
           || CASE WHEN active OR jobname IS NULL THEN '' ELSE format(
                E'\\nSELECT cron.alter_job((SELECT jobid FROM cron.job WHERE jobname = %L), active := false);',
                jobname) END
      FROM cron.job ORDER BY jobid;"
} > "$out/extras.sql"
ro_psql -c "SELECT coalesce(jobname, '(unnamed) ' || schedule) FROM cron.job ORDER BY 1" > "$out/cron_jobs.txt"

# 5. Structure of Supabase's auth + storage schemas (only for the test restore).
log "Dumping auth/storage structure (for the test restore)"
pg "$client_image" "$out" pg_dump -d "$PGURL" --schema-only --quote-all-identifiers \
    --schema=auth --schema=storage \
  | sed -E 's/^\\(un)?restrict .*$/-- &/' \
  | sed -E 's/^SET transaction_timeout = 0;/-- &/' \
  | LC_ALL=C awk -v internal="$internal_regex" '
      # Comment out triggers and policies that point at app objects: extras.sql has them,
      # and they can only be created after schema.sql.
      function flush(   s, rest, i, app) {
        rest = buf; app = 0
        while (match(rest, /"[^"]+"\./)) {
          s = substr(rest, RSTART + 1, RLENGTH - 3); rest = substr(rest, RSTART + RLENGTH)
          if (s !~ internal && s != "new" && s != "old") app = 1
        }
        if (app) gsub(/(^|\n)/, "&-- ", buf)
        print buf; buf = ""; in_stmt = 0
      }
      in_stmt { buf = buf "\n" $0; if ($0 ~ /;$/) flush(); next }
      /^CREATE (OR REPLACE )?(POLICY|TRIGGER) / { buf = $0; in_stmt = 1; if ($0 ~ /;$/) flush(); next }
      { print }
      END { if (in_stmt) print buf }' \
  > "$out/managed_schema.sql"

# 6. Data. Triggers are switched off while loading, so rows come back exactly as they were.
log "Dumping data"
{
  echo "SET session_replication_role = replica;"
  pg "$client_image" "$out" pg_dump -d "$PGURL" --data-only --quote-all-identifiers \
      "${data_flags[@]}" "${data_tables[@]}" \
    | sed -E 's/^\\(un)?restrict .*$/-- &/' \
    | sed -E 's/^SET transaction_timeout = 0;/-- &/'
  echo "RESET ALL;"
} > "$out/data.sql"

# 7. What a restore must bring back.
log "Listing tables and counting rows"
ro_psql -c "
  SELECT n.nspname || '.' || c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind IN ('r', 'p') AND n.nspname !~ '$internal_regex'
   ORDER BY 1;" > "$out/tables.txt"

# Rows per table, counted from the COPY blocks in data.sql (one line per row).
awk '
  /^COPY "[^"]+"\."[^"]+" / { split($2, a, "\""); t = a[2] "." a[4]; n = 0; in_copy = 1; next }
  in_copy && /^\\\.$/ { print t "\t" n; in_copy = 0; next }
  in_copy { n++ }
' "$out/data.sql" | sort > "$out/row_counts.txt"

{
  echo "created_utc=$(date -u +%FT%TZ)"
  echo "server_version=$server_version"
  echo "server_version_num=$server_num"
  echo "pg_dump=$dump_version"
  echo "client_image=$client_image"
  echo "app_tables=$(wc -l < "$out/tables.txt")"
  echo "tables_with_data_dump=$(wc -l < "$out/row_counts.txt")"
  echo "total_rows=$(awk -F'\t' '{s += $2} END {print s + 0}' "$out/row_counts.txt")"
} > "$out/manifest.txt"

[ -s "$out/schema.sql" ] && [ -s "$out/data.sql" ] && [ -s "$out/tables.txt" ] \
  || die "Backup files are empty"
grep -q '^-- PostgreSQL database dump complete' "$out/schema.sql" || die "schema.sql is incomplete"
grep -q '^-- PostgreSQL database dump complete' "$out/data.sql" || die "data.sql is incomplete"
log "Backup written: $(du -sh "$out" | cut -f1), $(sed -n 's/^app_tables=//p' "$out/manifest.txt") app tables, $(sed -n 's/^total_rows=//p' "$out/manifest.txt") rows"
