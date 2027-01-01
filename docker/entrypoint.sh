#!/bin/sh
set -e
cd /var/www/html

run() { su -s /bin/sh -c "$1" www-data; }

chown -R www-data:www-data storage bootstrap/cache

# Kunci enkripsi: dari .env, atau dibuat sekali lalu disimpan di volume storage.
if [ -z "$APP_KEY" ]; then
    KEY_FILE=storage/app/app.key
    if [ ! -s "$KEY_FILE" ]; then
        (umask 077; php -r 'echo "base64:".base64_encode(random_bytes(32));' > "$KEY_FILE")
        chown www-data:www-data "$KEY_FILE"
    fi
    APP_KEY=$(cat "$KEY_FILE")
    export APP_KEY
fi

run "php artisan config:cache && php artisan route:cache && php artisan view:cache" > /dev/null

# Layanan "migrate" saja yang memegang akun pemilik tabel.
if [ "$1" = "app-migrate" ]; then
    tries=0
    until run "php artisan migrate --database=owner --force"; do
        tries=$((tries + 1))
        if [ "$tries" -ge 10 ]; then
            echo "Migrasi gagal. Periksa pesan di atas dan DB_* di .env." >&2
            exit 1
        fi
        echo "Mencoba lagi ($tries/10)..." >&2
        sleep 3
    done
    run "php artisan finance:admin"
    exit 0
fi

[ "$1" = "apache2-foreground" ] && exec "$@"

exec su -s /bin/sh -c 'exec "$0" "$@"' www-data -- "$@"
