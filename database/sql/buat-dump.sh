#!/bin/sh
# Membuat ulang kollaruma.sql (struktur dan aturan akses) dan kollaruma-demo.sql (ditambah data contoh fiktif).
# Memakai database sementara "kollaruma_dump" di server yang sudah menjalankan database/access/roles.sql.
# Contoh: PSQL="psql -U postgres" PG_DUMP="pg_dump -U postgres" DB_HOST=... DB_PORT=... DB_PASSWORD=... DB_OWNER_PASSWORD=... DB_WORKER_PASSWORD=... sh database/sql/buat-dump.sh
set -e
cd "$(dirname "$0")/../.."
export DB_CONNECTION=pgsql DB_DATABASE=kollaruma_dump CACHE_STORE=array SESSION_DRIVER=array
PSQL="${PSQL:-psql -U postgres}"
PG_DUMP="${PG_DUMP:-pg_dump -U postgres}"
save() { $PG_DUMP -d "$DB_DATABASE" --no-comments | sed '/^\\\(un\)\{0,1\}restrict/d; /^-- Dumped/d' > "$1"; }
$PSQL -q -d postgres -c "DROP DATABASE IF EXISTS $DB_DATABASE" -c "CREATE DATABASE $DB_DATABASE TEMPLATE template0 OWNER kollaruma_owner"
$PSQL -q -d "$DB_DATABASE" -c "ALTER SCHEMA public OWNER TO kollaruma_owner"
php artisan migrate --database=owner --force
save database/sql/kollaruma.sql
php artisan db:seed --force
save database/sql/kollaruma-demo.sql
$PSQL -q -d postgres -c "DROP DATABASE $DB_DATABASE"
