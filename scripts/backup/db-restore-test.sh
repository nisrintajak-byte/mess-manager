#!/usr/bin/env bash
# Proves that a backup made by db-backup.sh can be restored: starts an empty throwaway
# Supabase Postgres in Docker, restores the backup into it, and checks that every table came
# back with the same number of rows. Exits non-zero if anything is missing or different.
# It never touches the real database.
#
# Usage: scripts/backup/db-restore-test.sh <backup-dir>
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

[ $# -eq 1 ] || die "usage: $0 <backup-dir>"
dir=$(cd "$1" && pwd)
for f in roles.sql schema.sql extras.sql data.sql managed_schema.sql tables.txt row_counts.txt cron_jobs.txt manifest.txt; do
  [ -f "$dir/$f" ] || die "$f is missing from the backup"
done

# The same Postgres build Supabase runs. Its major version must match the backed-up server.
image=${RESTORE_TEST_IMAGE:-supabase/postgres:17.6.1.147}
server_num=$(sed -n 's/^server_version_num=//p' "$dir/manifest.txt")
image_major=$(sed -E 's/.*:([0-9]+)\..*/\1/' <<<"$image")
(( image_major == server_num / 10000 )) || die "Test image $image is Postgres $image_major but the database is $((server_num / 10000)). Update RESTORE_TEST_IMAGE in .github/workflows/db-backup.yml."
client_image="postgres:$image_major"

name="mm-restore-test-$$"
pass=$(head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
port=${RESTORE_TEST_PORT:-54329}
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT

log "Starting empty test database ($image)"
docker run -d --name "$name" -p "127.0.0.1:$port:5432" -e POSTGRES_PASSWORD="$pass" \
  "$image" postgres -c config_file=/etc/postgresql/postgresql.conf >/dev/null

# Run psql in the test database as the given role.
as() { PGURL="postgresql://$1:$pass@127.0.0.1:$port/postgres" pg "$client_image" "$dir" psql -X -q -v ON_ERROR_STOP=1 -d "postgresql://$1:$pass@127.0.0.1:$port/postgres" "${@:2}"; }

# The image initialises itself and restarts once; wait until it is up for good.
ready=0
for _ in $(seq 1 90); do
  if as supabase_admin -At -c "SELECT 1 FROM pg_roles WHERE rolname = 'authenticated'" 2>/dev/null | grep -q 1; then
    ready=$((ready + 1)); [ "$ready" -ge 3 ] && break
  else
    ready=0
  fi
  sleep 2
done
[ "$ready" -ge 3 ] || { docker logs "$name" 2>&1 | tail -20 >&2; die "Test database did not start"; }

# A new Supabase project already has auth + storage tables at the platform's current version.
# The bare image has older ones, so replace them with the structure saved in the backup.
log "Preparing auth/storage tables"
as supabase_admin -c 'DROP SCHEMA IF EXISTS auth CASCADE' -c 'DROP SCHEMA IF EXISTS storage CASCADE' 2>/dev/null
as supabase_admin --single-transaction -f managed_schema.sql >/dev/null

# The real restore steps from docs/BACKUP.md, in one transaction: any error stops everything.
log "Restoring backup"
as postgres --single-transaction -f roles.sql -f schema.sql -f extras.sql -f data.sql >/dev/null \
  || die "Restore failed. The backup could not be loaded into an empty database."

PGURL="postgresql://postgres:$pass@127.0.0.1:$port/postgres" "$here/db-verify.sh" "$dir" \
  || die "Test restore found problems (see above)"
echo "RESTORE TEST PASSED"
