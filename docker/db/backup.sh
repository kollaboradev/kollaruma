#!/bin/bash
# Backup terenkripsi (gpg, AES-256) dan pemulihannya. Dipakai lewat layanan "backup":
#   docker compose exec backup bash /backup.sh buat                  membuat backup sekarang
#   docker compose exec backup bash /backup.sh uji [berkas]          memulihkan ke database sementara, memeriksa, lalu menghapusnya
#   docker compose exec backup bash /backup.sh pulihkan berkas nama  memulihkan ke database BARU, database berjalan tidak disentuh
set -euo pipefail
umask 077
export GNUPGHOME=/tmp/gnupg
mkdir -p "$GNUPGHOME"

encrypt() { gpg --batch --quiet --yes --pinentry-mode loopback --passphrase-fd 3 --symmetric --cipher-algo AES256 -o "$1" 3<<<"$BACKUP_PASSWORD"; }
decrypt() { gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 --decrypt "$1" 3<<<"$BACKUP_PASSWORD"; }
latest() { ls -1 /backup/kollaruma-*.dump.gpg 2>/dev/null | tail -1; }
query() { psql -v ON_ERROR_STOP=1 -AtqX "$@"; }

create() {
    local file="/backup/kollaruma-$(date +%Y%m%d-%H%M%S).dump.gpg"
    pg_dump -Fc | encrypt "$file.part"
    # Dibaca ulang seluruhnya sebelum dianggap jadi.
    decrypt "$file.part" | pg_restore -f /dev/null
    mv "$file.part" "$file"
    # Kunci aplikasi diperlukan untuk membuka data verifikasi dua langkah.
    [ -s /storage/app/app.key ] && encrypt "${file%.dump.gpg}.key.gpg" < /storage/app/app.key
    find /backup -maxdepth 1 -name 'kollaruma-*.gpg' -mtime "+${BACKUP_KEEP_DAYS:-14}" -delete
    echo "Backup jadi: $(basename "$file") ($(du -h "$file" | cut -f1))"
}

restore() {
    [ -s "$1" ] || { echo "Berkas backup tidak ditemukan." >&2; exit 1; }
    [ -z "$(query -d postgres -v n="$2" <<<"SELECT 1 FROM pg_database WHERE datname = :'n'")" ] || { echo "Database $2 sudah ada. Pakai nama baru." >&2; exit 1; }
    query -d postgres -v n="$2" <<<'CREATE DATABASE :"n" TEMPLATE template0 OWNER kollaruma_owner; REVOKE ALL ON DATABASE :"n" FROM PUBLIC; GRANT CONNECT ON DATABASE :"n" TO kollaruma_app, kollaruma_worker;'
    if ! decrypt "$1" | pg_restore --exit-on-error --single-transaction -d "$2"; then
        query -d postgres -v n="$2" <<<'DROP DATABASE :"n"'
        echo "Pemulihan gagal, database $2 dibatalkan. Periksa BACKUP_PASSWORD dan berkasnya." >&2; exit 1
    fi
}

# Jumlah tabel, tabel dengan Row Level Security yang dipaksakan, aturan akses, dan isi setiap tabel.
summary() {
    query -d "$1" <<'SQL'
SELECT 'tabel|' || count(*) FROM pg_class WHERE relkind = 'r' AND relnamespace = 'public'::regnamespace;
SELECT 'tabel dengan RLS|' || count(*) FROM pg_class WHERE relkind = 'r' AND relnamespace = 'public'::regnamespace AND relrowsecurity AND relforcerowsecurity;
SELECT 'aturan akses|' || count(*) FROM pg_policies;
SELECT 'hak akses|' || count(*) FROM information_schema.role_table_grants WHERE grantee IN ('kollaruma_app', 'kollaruma_worker');
SELECT format('SELECT %L || count(*) FROM public.%I', 'isi ' || relname || '|', relname) FROM pg_class
WHERE relkind = 'r' AND relnamespace = 'public'::regnamespace AND relname NOT IN ('sessions', 'cache', 'cache_locks') ORDER BY relname \gexec
SQL
}

check() {
    local file="${1:-$(latest)}" name="uji_pulih_$$"
    trap 'query -d postgres -c "DROP DATABASE IF EXISTS '"$name"'"' EXIT
    restore "$file" "$name"
    summary "$name" > /tmp/hasil; summary "$PGDATABASE" > /tmp/berjalan
    echo "Diuji: $(basename "$file")"
    head -4 /tmp/hasil
    if ! diff <(head -4 /tmp/berjalan) <(head -4 /tmp/hasil) > /dev/null; then
        echo "GAGAL: susunan tabel atau aturan akses berbeda dari database berjalan." >&2; exit 1
    fi
    if diff /tmp/berjalan /tmp/hasil > /tmp/beda; then
        echo "BERHASIL: aturan akses dan jumlah baris semua tabel sama dengan database berjalan."
    else
        echo "BERHASIL dipulihkan. Jumlah baris berbeda (< berjalan, > backup), wajar bila ada catatan baru setelah backup:"; grep '^[<>]' /tmp/beda
    fi
}

case "${1:-}" in
    buat) create ;;
    uji) check "${2:-}" ;;
    pulihkan)
        [ $# -eq 3 ] || { echo "Pakai: pulihkan berkas nama_database_baru" >&2; exit 1; }
        restore "$2" "$3"; summary "$3"
        echo "Selesai. Isi DB_DATABASE=$3 di .env, lalu jalankan docker compose up -d." ;;
    jadwal)
        while true; do
            wait=$(( $(date -d "$BACKUP_TIME" +%s) - $(date +%s) ))
            [ "$wait" -gt 0 ] || wait=$(( $(date -d "tomorrow $BACKUP_TIME" +%s) - $(date +%s) ))
            sleep "$wait" & wait $!
            (create && check) || echo "BACKUP GAGAL $(date '+%F %T'), periksa segera." >&2
        done ;;
    *) sed -n '2,5p' "$0"; exit 1 ;;
esac
