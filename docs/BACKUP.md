# Database backup and restore

Mess Manager's database is on **Supabase** (project `egylgjgimuytmnmrvzhs`, region ap-south-1,
PostgreSQL 17). The project is on the **Free plan**, and Supabase keeps **no backups** of Free
projects. (Pro keeps 7 days of daily backups; Point-in-Time Recovery is a paid add-on on top of
Pro.) So this GitHub backup is the only copy of the data outside Supabase.

## What runs every night

The workflow [`.github/workflows/db-backup.yml`](../.github/workflows/db-backup.yml) runs every
night at **22:00 UTC** (1:00 AM Kuwait/Saudi, 2:00 AM UAE), and any time you press
**Run workflow**. It:

1. **Takes a full backup with `pg_dump`.** It only reads; nothing in the database is changed.
   The `pg_dump` version is checked to be the same as the database or newer.
2. **Test-restores it** into an empty throwaway Supabase Postgres, then checks that every app
   table is back and every table has the same number of rows. If anything is missing, the job
   fails and GitHub emails you.
3. **Encrypts it** with your `BACKUP_PASSPHRASE` (gpg, AES256).
4. **Keeps it for 30 days** as a file attached to that run (a GitHub "artifact").

### What is in a backup

| File | What it holds |
| --- | --- |
| `schema.sql` | App schemas (`public`, `legacy_attempt`): tables, views, functions, triggers, RLS policies, grants, extensions |
| `extras.sql` | App things on Supabase's own tables: the `on_auth_user_created` trigger on `auth.users`, RLS policies on storage, and the scheduled cron jobs |
| `data.sql` | All rows: app tables, `auth.users` and logins (`auth.identities`, …), storage bucket settings and file records |
| `roles.sql` | Custom database roles (Supabase's own roles are left out) |
| `managed_schema.sql` | Structure of Supabase's `auth` and `storage` schemas. Used only by the test restore; a new Supabase project already has these |
| `tables.txt`, `row_counts.txt`, `cron_jobs.txt` | What a restore must bring back, used for the checks |
| `manifest.txt` | Date, database version, pg_dump version |

**Not in the backup** (Supabase's own managed parts, or not in the database at all):

- **Uploaded files** (receipts, payment proofs, avatars). Only their records are in the backup;
  the files themselves are in Supabase Storage.
- **Vault secrets** (for example `mm_worker_secret`, used by the cron jobs).
- **Edge Functions and their secrets**, **Auth settings** (Google sign-in, redirect URLs, SMTP,
  email templates). The functions' code is in this repo under `supabase/functions`.
- Supabase-managed schemas such as `realtime`, `vault`, `graphql`, `net` and the internal
  `storage`/`auth` structure. They come with every new Supabase project.

## One-time setup: the two secrets

Add both at **GitHub → this repo → Settings → Secrets and variables → Actions → New repository secret**:
<https://github.com/nisrintajak-byte/mess-manager/settings/secrets/actions/new>

### `BACKUP_DATABASE_URL`

The database connection string, **Session pooler** version.

1. Open Supabase **Connect**:
   <https://supabase.com/dashboard/project/egylgjgimuytmnmrvzhs?showConnect=true>
2. Choose **Connection string → Session pooler** (port **5432**). It looks like
   `postgresql://postgres.egylgjgimuytmnmrvzhs:[YOUR-PASSWORD]@aws-…-ap-south-1.pooler.supabase.com:5432/postgres`
3. Replace `[YOUR-PASSWORD]` with the database password. If you do not know it, you can reset it
   at <https://supabase.com/dashboard/project/egylgjgimuytmnmrvzhs/database/settings>. If the
   password has characters like `@ # / ? %`, use a password with only letters and numbers, or
   the string will not work.

Why not the "Direct connection" (`db.egylgjgimuytmnmrvzhs.supabase.co`)? On Supabase it only
works over IPv6 (unless you buy the IPv4 add-on), and GitHub's machines only have IPv4. The
Session pooler is a full, unpooled-per-session connection, so `pg_dump` works normally.
Do **not** use the Transaction pooler (port 6543).

### `BACKUP_PASSPHRASE`

The password that locks the backup file. Make it long (at least 16 characters; 4–5 random
words is good) and **save it in your password manager**. Without it, no one, including you,
can open a backup. GitHub never shows a secret again after you save it.

## Running it the first time

1. Open <https://github.com/nisrintajak-byte/mess-manager/actions/workflows/db-backup.yml>
2. Click **Run workflow** → **Run workflow**.
3. After 2–4 minutes it should show a green tick. Open the run: the summary says how many tables
   and rows were saved, and the backup file is under **Artifacts** at the bottom.

**Emails on failure:** GitHub emails you when a scheduled run fails, if this is turned on at
<https://github.com/settings/notifications> → **Actions** → **Email** (and "Only notify for
failed workflows"). GitHub sends scheduled-run emails to the person who last changed the
schedule in the workflow file.

**Note:** in a public repository GitHub pauses scheduled workflows if there has been no activity
(no commits) for 60 days. GitHub emails you before that; you can switch it back on in the
Actions tab.

**Public repository:** anyone signed in to GitHub can download artifacts of a public repository.
The backup is encrypted, so they only get unreadable data, but keep the passphrase strong and
secret. The workflow shows a warning on every run while the repository is public.

## How to restore

Use this when the database is lost or damaged. Always restore into a **new, empty Supabase
project**, check it, and only then switch the app to it. Never restore on top of the live
database.

You need **Docker Desktop** (<https://www.docker.com/products/docker-desktop/>) running on your
computer. All commands below run inside Docker, so nothing else needs to be installed. The
commands are for Mac/Linux Terminal; on Windows, use WSL or Git Bash.

### 1. Download the backup

1. Open the backup runs: <https://github.com/nisrintajak-byte/mess-manager/actions/workflows/db-backup.yml>
2. Click the newest run with a green tick (or the date you want).
3. Under **Artifacts**, download `mess-manager-db-YYYY-MM-DD-runN`. You get a `.zip` file.
4. Make a new folder, move the zip there, open Terminal in that folder and unzip it:

```bash
unzip mess-manager-db-*.zip
```

### 2. Decrypt

```bash
docker run --rm -it -v "$PWD":/work -w /work postgres:17 \
  gpg --output backup.tar.gz --decrypt mess-manager-db-*.tar.gz.gpg
tar -xzf backup.tar.gz
```

It asks for `BACKUP_PASSPHRASE`. You now have a `db-backup` folder.

### 3. Create a new, empty Supabase project

1. <https://supabase.com/dashboard/new> → same organization, region **South Asia (Mumbai)**.
2. Choose a database password with only letters and numbers, and note it.
3. When it is ready, open its **Connect** panel, copy the **Session pooler** string, put the
   password in, and store it for the next step:

```bash
export NEW_DB_URL='postgresql://postgres.NEWREF:PASSWORD@aws-…-ap-south-1.pooler.supabase.com:5432/postgres'
```

### 4. Restore into the new project

```bash
docker run --rm -it -v "$PWD/db-backup":/work -w /work -e NEW_DB_URL postgres:17 \
  psql "$NEW_DB_URL" --single-transaction -v ON_ERROR_STOP=1 \
    -f roles.sql -f schema.sql -f extras.sql -f data.sql
```

It runs as one transaction: if anything fails, nothing is kept and you can run it again after
fixing the problem. Do **not** load `managed_schema.sql`; the new project already has those
tables.

### 5. Check the row counts

From a copy of this repository:

```bash
PGURL="$NEW_DB_URL" scripts/backup/db-verify.sh /path/to/db-backup
```

It prints `OK: all N app tables are there, row counts match …` or lists every missing table and
wrong count. (Without the repository: open `db-backup/row_counts.txt` and compare a few numbers
with `select count(*) from public.rooms;` and so on in the new project's SQL Editor.)

### 6. Put back what is not in the backup

1. **Vault secret** `mm_worker_secret`: create it again in the new project (any long random
   value). In the SQL Editor:
   `select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'mm_worker_secret');`
2. **Edge Functions**: deploy `supabase/functions/*` to the new project and set their secrets
   (Dashboard → Edge Functions → Secrets).
3. **Cron jobs** call `https://egylgjgimuytmnmrvzhs.supabase.co/functions/v1/…`. Change them to
   the new project's address: in the SQL Editor, `select jobname, command from cron.job;` and
   run `select cron.schedule('<jobname>', '<schedule>', $$<command with the new URL>$$);` for each.
4. **Auth settings**: Google sign-in, Site URL and redirect URLs, SMTP (Resend), email templates.
5. **Uploaded files**: if the old project still exists, copy the `room-files`, `avatars` and
   `job-files` buckets across. If it is gone, the files cannot be recovered from this backup.

### 7. Switch the app to the new database

1. In the new project, copy the **Project URL** and the **publishable key**
   (Dashboard → Settings → API Keys).
2. Put them in `EXPO_PUBLIC_SUPABASE_URL` and `EXPO_PUBLIC_SUPABASE_KEY` in `.env.example`
   and in the fallback values in `src/lib/supabase.ts`.
3. Rebuild and publish the web app and the Android app.
4. Update `BACKUP_DATABASE_URL` to the new project's Session pooler string so backups continue.
5. Users keep their accounts and passwords, but everyone has to sign in again.

## Changing things

- **Time of day:** the `cron:` line in the workflow, in UTC.
- **Days kept:** `retention-days` in the workflow (GitHub allows up to 90 for public repos).
- **Database upgraded to a new Postgres version:** the job fails with a clear message; update
  `RESTORE_TEST_IMAGE` in the workflow to a `supabase/postgres` tag of the new major version.
- **Test the scripts locally** (needs Docker):
  `BACKUP_DATABASE_URL=... scripts/backup/db-backup.sh /tmp/db-backup && scripts/backup/db-restore-test.sh /tmp/db-backup`
