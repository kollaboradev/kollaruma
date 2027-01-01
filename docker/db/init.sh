#!/bin/bash
# Dijalankan image PostgreSQL sekali, saat volume database masih kosong.
set -e
for name in OWNER_PASSWORD APP_PASSWORD WORKER_PASSWORD; do
    [ -n "${!name}" ] || { echo "Kata sandi database belum lengkap di .env ($name)." >&2; exit 1; }
done
run() { psql -v ON_ERROR_STOP=1 -q -U postgres -d "$POSTGRES_DB" "$@"; }
run -v owner_password="$OWNER_PASSWORD" -v app_password="$APP_PASSWORD" -v worker_password="$WORKER_PASSWORD" -f /access/roles.sql
run -v db="$POSTGRES_DB" <<'SQL'
ALTER DATABASE :"db" OWNER TO kollaruma_owner;
ALTER SCHEMA public OWNER TO kollaruma_owner;
REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT CONNECT ON DATABASE :"db" TO kollaruma_app, kollaruma_worker;
SQL
