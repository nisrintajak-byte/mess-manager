# Shared helpers for the database backup scripts. Source this file; do not run it.
#
# All PostgreSQL client tools (pg_dump, pg_dumpall, psql) run inside the official
# `postgres:<major>` Docker image, so the client version always matches (or is newer than)
# the database server, with nothing to install on the machine.

set -euo pipefail

# Schemas that the platform (Supabase) creates and manages itself. A new Supabase project
# already has them, so they are left out of schema.sql. Same list as `supabase db dump`.
INTERNAL_SCHEMAS='information_schema|pg_*|_analytics|_realtime|_supavisor|auth|etl|extensions|pgbouncer|realtime|storage|supabase_functions|supabase_migrations|cron|dbdev|graphql|graphql_public|net|pgmq|pgsodium|pgsodium_masks|pgtle|repack|tiger|tiger_data|timescaledb_*|_timescaledb_*|topology|vault'

# Schemas whose DATA is left out of data.sql. auth and storage are NOT in this list: their rows
# (users, logins, bucket settings, file records) are backed up. Scheduled cron jobs are saved
# as cron.schedule() calls in extras.sql instead, because cron.job cannot be loaded directly.
DATA_EXCLUDED_SCHEMAS='information_schema|pg_*|cron|graphql|graphql_public|pgsodium|pgsodium_masks|pgtle|repack|tiger|tiger_data|timescaledb_*|_timescaledb_*|topology|vault|etl|extensions|pgbouncer|realtime|supabase_migrations|_analytics|_realtime|_supavisor'

# Tables whose data is managed by the platform (migration history) or that cannot be
# restored by the postgres role.
DATA_EXCLUDED_TABLES='auth.schema_migrations storage.migrations supabase_functions.migrations storage.buckets_vectors storage.vector_indexes'

# Roles that exist in every Supabase project and must not be created or altered by a restore.
RESERVED_ROLES='anon|authenticated|authenticator|cli_login_.*|dashboard_user|pgbouncer|postgres|service_role|supabase_.*|pgsodium_keyholder|pgsodium_keyiduser|pgsodium_keymaker|pgtle_admin'

log() { printf '%s  %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error title=backup::$*"; fi
  log "ERROR: $*"
  exit 1
}

# Turn "a|b|c" into "--flag=a --flag=b --flag=c".
expand_flags() { local flag=$1 list=$2 out=() item; IFS='|' read -ra items <<<"$list"
  for item in "${items[@]}"; do out+=("$flag=$item"); done; printf '%s\n' "${out[@]}"; }

# Run a postgres client tool in Docker. Usage: pg <image> <workdir> <command...>
# The connection string is passed as the PGURL environment variable, never on a command line.
pg() {
  local image=$1 workdir=$2; shift 2
  docker run --rm -i --network host \
    -e PGURL -e PGCONNECT_TIMEOUT=30 \
    -u "$(id -u):$(id -g)" \
    -v "$workdir":/work -w /work \
    "$image" "$@"
}
