# kollaruma

Aplikasi pencatatan keuangan untuk banyak keluarga. Data setiap keluarga terpisah di tingkat database. Dibuka dari iPhone (bisa dipasang ke Layar Utama) maupun komputer.

![Beranda](docs/beranda.png)

![Anggota keluarga](docs/anggota.png)

![Investasi](docs/investasi.png)

## Fitur

- **Banyak keluarga, banyak pengguna**: setiap orang masuk dengan akunnya sendiri. Pemilik mengundang pasangan, anak, atau orang lain lewat email.
- **Peran dan izin**: Pemilik, Pengelola, Anggota, Anak, Pengamat, dan peran buatan sendiri lewat checklist. Tabelnya di [docs/KEAMANAN.md](docs/KEAMANAN.md).
- **Bersama atau Pribadi**: rekening pribadi hanya terlihat pemiliknya, dan tidak masuk total keluarga kecuali diizinkan.
- **Dashboard anak**: uang saku, transaksi, dan target tabungannya saja.
- **Keamanan akun**: verifikasi email, verifikasi dua langkah, daftar perangkat, riwayat aktivitas, ekspor data, dan penghapusan akun.
- **Tampilan siang dan malam**: tombol bulan atau matahari ada di sebelah nama aplikasi di menu, di samping sapaan Beranda pada HP, dan di halaman masuk. Pilihannya diingat di setiap perangkat.
- **Sisa saldo**: muncul saat mencatat. Transaksi ditolak bila saldo tidak cukup, kecuali kartu kredit dan paylater. Transaksi rutin menunggu sampai saldonya cukup.
- **Transaksi**: pemasukan, pengeluaran, dan transfer dengan biaya admin. Setiap transaksi bisa ditandai untuk siapa: rumah tangga, pribadi, istri, anak 1, anak 2, atau orang tua.
- **Rekening**: bank, e-wallet, tunai, tabungan, serta kartu kredit dan paylater.
- **Bagan akun (COA)**: akun beban, pendapatan, aset, liabilitas, dan ekuitas bisa ditambah, diganti nama, dan diberi kode sendiri di menu **Akun & saldo awal**. Akun yang tidak dipakai bisa dihapus, akun beban atau pendapatan yang sudah dipakai bisa dihapus setelah transaksinya dipindahkan, dan akun bawaan yang dihapus bisa dikembalikan.
- **Saldo awal**: semua rekening dan akun diisi dalam satu halaman, kekayaan bersih awal dihitung otomatis. Saldo awal juga bisa diubah langsung dari form Ubah akun.
- **Beranda**: kekayaan bersih, persentase pemasukan terpakai, catatan otomatis bulan ini, arus kas 6 bulan, pembagian pengeluaran, susunan kekayaan, kalender belanja, pengeluaran per anggota, daya tahan dana, target, investasi, tagihan, dan anggaran.
- **Paylater dan kartu kredit**: pilih belanja yang dibayar dan isi jumlah bayarnya, sekali lunas atau cicilan. Selisih dari harga belanja otomatis menjadi beban bunga paylater. Belanja yang belum dibayar punya tombol Bayar langsung di daftar transaksi.
- **Aset**: penyusutan otomatis tiap bulan (garis lurus atau saldo menurun ganda), penilaian ulang properti, dan pencatatan penjualan.
- **Utang dan piutang**: cicilan memotong saldo rekening, pokok dan bunga dipisah, simulasi snowball dan avalanche.
- **Investasi**: emas per merek dan berat keping, saham, reksa dana, deposito, obligasi, kripto, P2P, dan usaha. Setiap pembelian menampilkan tanggal, jumlah, harga beli, nilai sekarang, dan naik turunnya. Rinciannya ada di bagian [Investasi dan harga pasar](#investasi-dan-harga-pasar).
- **Beli dan jual**: tambah aset, jual aset, tambah investasi, dan jual investasi tersedia di halaman Aset dan Investasi.
- **Anggaran, target, dana darurat, dan transaksi rutin otomatis.**
- **Analisa keuangan seperti konsultan**: skor kesehatan 0 sampai 100, 16 rasio dengan rumus memakai angka sendiri, prioritas bernominal dan bertenggat, rencana aksi 30 hari, 90 hari, dan 12 bulan yang bisa dicentang, simulasi "bagaimana jika", perbandingan avalanche dan snowball, serta progres tujuan. Rinciannya di bagian [Analisa keuangan](#analisa-keuangan).
- **Rekening dan penyedianya**: saat menambah rekening, pilih bank, e-wallet, kartu kredit, atau paylater dari daftar, atau ketik namanya bila tidak ada. Warna dan huruf penandanya mengikuti pilihan itu. Logo tidak disertakan karena merupakan merek terdaftar yang pemakaiannya perlu izin. Tiap rekening bisa dipasangi gambar logo sendiri, yang dikecilkan di browser lalu disimpan di database Anda. Daftar penyedianya ada di `app/Support/Brands.php`.
- **Laporan akuntansi**: posisi keuangan, analisa keuangan, laba rugi, arus kas, perubahan ekuitas, catatan, neraca saldo, buku besar, jurnal umum, bagan akun, daftar aset, investasi, rincian pembelian investasi, utang, kartu kredit dan paylater, piutang, realisasi anggaran, dan pengeluaran per anggota keluarga. Semuanya bisa diunduh ke Excel atau dicetak ke PDF.
- **Cetak PDF dengan pratinjau**: kertas A4 atau F4 (215 x 330 mm), portrait atau landscape, pilihan font, ukuran huruf, margin, dan kolom tanda tangan.

Bagan akun lengkap ada di [docs/COA.md](docs/COA.md).

## Teknologi

| Bagian | Versi |
| --- | --- |
| Framework | Laravel 13 |
| PHP | 8.4 (Apache, image `php:8.4-apache`) |
| Database | PostgreSQL 18 dengan Row Level Security |
| Login | Laravel Fortify |
| Tampilan | Blade, Alpine.js 3, Tailwind CSS 4, Chart.js 4 |
| Huruf | Montserrat (judul dan angka utama), Open Sans (bacaan), dan Roboto (angka dan data), disimpan di server sendiri |
| PDF | tFPDF, pdf.js untuk pratinjau |
| Node.js | 22, hanya saat membangun image |

## Menjalankan di server

Kebutuhan: Docker Engine dengan plugin Compose 2.20.2 atau lebih baru.

Memakai Easypanel? Ikuti [Deploy di Easypanel](#deploy-di-easypanel).

```bash
git clone <alamat-repo> kollaruma && cd kollaruma
cp .env.example .env
nano .env
docker compose up -d --build
```

Isi minimal di `.env`:

| Variabel | Isi |
| --- | --- |
| `APP_URL` | Alamat aplikasi, misalnya `https://keuangan.domainanda.com` |
| `DB_PASSWORD`, `DB_OWNER_PASSWORD`, `DB_WORKER_PASSWORD`, `DB_ROOT_PASSWORD` | Empat kata sandi berbeda, masing-masing hasil `openssl rand -hex 24` |
| `BACKUP_PASSWORD` | Kunci pembuka backup. Simpan juga di luar server |
| `MAIL_*` | Server email (SMTP). Tanpa ini verifikasi dan undangan tidak terkirim |

Tabel dibuat otomatis. Orang pertama mendaftar dari aplikasi, atau isi `ADMIN_EMAIL` dan `ADMIN_PASSWORD` untuk membuat akun pertama yang emailnya sudah terverifikasi. Kata sandi database hanya dipasang saat volume masih kosong, jadi jangan diganti di `.env` saja. Aplikasi berjalan di `127.0.0.1:8080`. Bila ingin mencoba tanpa reverse proxy, isi `APP_BIND=0.0.0.0`, dan kosongkan `TRUSTED_PROXIES`.

### HTTPS

iPhone memerlukan HTTPS supaya aplikasi bekerja penuh. Contoh Nginx di server:

```nginx
server {
    listen 443 ssl;
    server_name keuangan.domainanda.com;
    ssl_certificate     /etc/letsencrypt/live/keuangan.domainanda.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/keuangan.domainanda.com/privkey.pem;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

Setelah HTTPS aktif, ubah `FORCE_HTTPS=true` dan `SESSION_SECURE_COOKIE=true`, lalu jalankan `docker compose up -d`.

Sebelum menerima pelanggan: aktifkan enkripsi disk di server, salin folder backup ke luar server, dan baca [risiko yang tersisa](docs/KEAMANAN.md#risiko-yang-tersisa).

### Memasang di iPhone

Buka alamatnya di Safari, tekan Bagikan, lalu pilih **Tambah ke Layar Utama**.

## Deploy di Easypanel

Pakai layanan jenis **Compose**, bukan App, karena kollaruma terdiri dari beberapa kontainer: halaman web, migrasi, proses harian, PostgreSQL, dan backup. Nama menu di bawah mengikuti [dokumentasi Easypanel](https://easypanel.io/docs/services/compose) dan bisa sedikit berbeda menurut versinya.

### Yang disiapkan

- Server dengan Easypanel terpasang, RAM minimal 2 GB, dan port 80 serta 443 terbuka.
- Domain atau subdomain dengan DNS record `A` ke IP server, misalnya `keuangan.domainanda.com`.
- Akun SMTP untuk mengirim email verifikasi, undangan, dan reset kata sandi.
- Lima kata sandi berbeda. Jalankan perintah ini lima kali di terminal server, lalu simpan hasilnya di pengelola kata sandi:

```bash
openssl rand -hex 24
```

### Langkah deploy

1. **Buat project** di Easypanel, misalnya `kollaruma`, lalu pilih **New Service > Compose**.
2. **Isi sumber kode** dengan pilihan **Git**:

   | Kolom | Isi |
   | --- | --- |
   | Repository URL | `https://github.com/kollaboradev/kollaruma.git` |
   | Branch | `main` |
   | Build Path | `/` |
   | Docker Compose File | `compose.yaml` |

3. **Isi environment**: tempel [isi env di bawah](#isi-env-untuk-easypanel), lengkapi nilainya, lalu **aktifkan Create .env file**. Tanpa pilihan ini deploy gagal, karena `compose.yaml` membaca berkas `.env`.
4. **Tekan Deploy.** Build pertama perlu beberapa menit. Peringatan tentang `ports` wajar: port itu hanya terbuka di `127.0.0.1`. Pastikan saja `APP_PORT` belum dipakai aplikasi lain.
5. **Tambahkan domain**:

   | Kolom | Isi |
   | --- | --- |
   | Host | `keuangan.domainanda.com` |
   | Compose service | `app` |
   | Port | `80` (port di dalam kontainer, bukan `APP_PORT`) |
   | Protokol ke kontainer | HTTP |
   | HTTPS | Aktif, sertifikat Let's Encrypt |

6. **Periksa hasilnya**: `https://keuangan.domainanda.com/up` harus terbuka tanpa kesalahan. Kontainer `migrate` memang berhenti setelah tabel selesai dibuat. Kontainer `app`, `scheduler`, `db`, dan `backup` harus tetap berjalan.
7. **Masuk** dengan `ADMIN_EMAIL` dan `ADMIN_PASSWORD`, atau daftar dari aplikasi. Setelah berhasil masuk, ganti kata sandinya dan kosongkan `ADMIN_PASSWORD` di environment.

### Isi env untuk Easypanel

Ganti semua nilai berawalan `GANTI_` dan alamat `domainanda.com`. Baris lain boleh dibiarkan. Isi rahasianya hanya di Easypanel, jangan di GitHub.

```dotenv
# Aplikasi
APP_NAME="kollaruma"
APP_ENV=production
APP_DEBUG=false
APP_KEY=
APP_URL=https://keuangan.domainanda.com
APP_TIMEZONE=Asia/Jakarta
APP_BIND=127.0.0.1
APP_PORT=8080

# Akun pertama
ADMIN_NAME="GANTI_NAMA"
ADMIN_EMAIL=GANTI_EMAIL
ADMIN_PASSWORD='GANTI_MINIMAL_8_KARAKTER'
ALLOW_REGISTRATION=true

# Email
MAIL_MAILER=smtp
MAIL_HOST=GANTI_HOST_SMTP
MAIL_PORT=587
MAIL_USERNAME=GANTI_USER_SMTP
MAIL_PASSWORD='GANTI_SANDI_SMTP'
MAIL_FROM_ADDRESS=noreply@domainanda.com
MAIL_FROM_NAME="kollaruma"

# Database
COMPOSE_PROFILES=db
DB_CONNECTION=pgsql
DB_HOST=db
DB_PORT=5432
DB_DATABASE=kollaruma
DB_USERNAME=kollaruma_app
DB_PASSWORD=GANTI_SANDI_1
DB_OWNER_USERNAME=kollaruma_owner
DB_OWNER_PASSWORD=GANTI_SANDI_2
DB_WORKER_USERNAME=kollaruma_worker
DB_WORKER_PASSWORD=GANTI_SANDI_3
DB_ROOT_PASSWORD=GANTI_SANDI_4

# Backup
BACKUP_PASSWORD=GANTI_SANDI_5
BACKUP_DIR=/var/backups/kollaruma

# HTTPS dan sesi
FORCE_HTTPS=true
SESSION_SECURE_COOKIE=true
TRUSTED_PROXIES=*
SESSION_DRIVER=database
SESSION_LIFETIME=10080
SESSION_ENCRYPT=true
CACHE_STORE=database
QUEUE_CONNECTION=sync
LOG_CHANNEL=stderr
LOG_LEVEL=warning
```

| Variabel | Wajib | Keterangan |
| --- | --- | --- |
| `APP_URL` | Ya | Alamat lengkap dengan `https://`, sama dengan domain di langkah 5 |
| `DB_PASSWORD`, `DB_OWNER_PASSWORD`, `DB_WORKER_PASSWORD`, `DB_ROOT_PASSWORD` | Ya | Empat kata sandi berbeda, huruf dan angka saja |
| `BACKUP_PASSWORD` | Ya | Tanpa ini backup tidak bisa dibuka. Simpan juga di luar server |
| `MAIL_*` | Ya | Tanpa SMTP, verifikasi, undangan, dan reset kata sandi tidak terkirim |
| `COMPOSE_PROFILES`, `DB_HOST` | Ya | Biarkan `db` agar PostgreSQL dan backup bawaan menyala |
| `FORCE_HTTPS`, `SESSION_SECURE_COOKIE` | Ya | `true`, karena HTTPS ditangani Easypanel |
| `BACKUP_DIR` | Disarankan | Alamat folder di server, di luar folder kode, supaya tidak ikut terhapus saat deploy ulang |
| `APP_BIND` | Disarankan | Biarkan `127.0.0.1`. Nilai lain membuka aplikasi tanpa HTTPS dan membuat `TRUSTED_PROXIES=*` tidak aman |
| `APP_PORT` | Disarankan | Ganti, misalnya `8085`, bila `8080` sudah dipakai |
| `ADMIN_*` | Opsional | Akun pertama yang emailnya langsung terverifikasi |
| `ALLOW_REGISTRATION` | Opsional | `false` bila hanya orang yang diundang yang boleh membuat akun |
| `APP_KEY` | Opsional | Kosong berarti dibuat otomatis dan disimpan di volume `storage` |

Tanda kutip tunggal pada kata sandi SMTP dan admin menjaga karakter seperti `$` dan `#` tetap utuh. Variabel lain, termasuk harga pasar dan penjelasan AI, ada di [Pengaturan `.env`](#pengaturan-env).

### Setelah berjalan

- **Mengubah env**: simpan, lalu tekan Deploy lagi. Jangan mengganti kata sandi `DB_*` dari sini, karena kata sandi itu hanya dipasang saat database pertama kali dibuat.
- **Memperbarui aplikasi**: buat backup dulu, lalu tekan Deploy. Tabel diperbarui otomatis.
- **Data** tersimpan di volume `dbdata` dan `storage`. Menghapus layanan di Easypanel bisa ikut menghapusnya, jadi salin backup ke luar server secara rutin.
- **Menjalankan perintah** lewat SSH server. Cari nama kontainernya dulu:

```bash
docker ps --format '{{.Names}}' | grep kollaruma
docker exec NAMA_KONTAINER_BACKUP bash /backup.sh buat
docker exec NAMA_KONTAINER_APP php artisan finance:prices
```

### Bila ada masalah

| Gejala | Yang diperiksa |
| --- | --- |
| `env file ... .env not found` | **Create .env file** belum aktif |
| `Isi DB_..._PASSWORD di .env` atau `Isi BACKUP_PASSWORD di .env` | Variabel yang disebut masih kosong |
| `port is already allocated` | Ganti `APP_PORT` |
| `502` atau `504` saat membuka domain | Domain harus ke service `app` port `80`. Periksa juga log `app` dan `migrate` |
| `password authentication failed` | Kata sandi `DB_*` berbeda dari saat database pertama dibuat. Kembalikan nilai lamanya |
| Migrasi gagal terhubung ke database padahal `db` berjalan | Mungkin ada aplikasi lain dengan service bernama `db` di jaringan yang sama. Isi `DB_HOST` dengan nama lengkap kontainer database dari `docker ps` |
| Email tidak terkirim | Periksa `MAIL_*` dan log `app`. Sebagian penyedia server memblokir port SMTP |

## Pengaturan `.env`

| Variabel | Bawaan | Keterangan |
| --- | --- | --- |
| `APP_NAME` | `"kollaruma"` | Nama yang tampil di aplikasi dan ikon |
| `APP_KEY` | kosong | Kunci enkripsi. Kosong berarti dibuat otomatis dan disimpan di volume `storage` |
| `APP_TIMEZONE` | `Asia/Jakarta` | Zona waktu |
| `APP_BIND`, `APP_PORT` | `127.0.0.1`, `8080` | Alamat dan port di server |
| `ALLOW_REGISTRATION` | `true` | `false` berarti hanya orang yang diundang yang bisa membuat akun |
| `ADMIN_NAME`, `ADMIN_EMAIL`, `ADMIN_PASSWORD` | | Akun pertama, opsional. Akun ini tidak bisa melihat keluarga lain |
| `MAIL_MAILER`, `MAIL_HOST`, `MAIL_PORT`, `MAIL_USERNAME`, `MAIL_PASSWORD`, `MAIL_FROM_ADDRESS`, `MAIL_FROM_NAME` | `smtp`, port `587` | Pengiriman email |
| `COMPOSE_PROFILES` | `db` | Kosongkan bila memakai server database sendiri |
| `DB_IMAGE` | `postgres:18` | Versi PostgreSQL bawaan |
| `DB_HOST`, `DB_PORT`, `DB_DATABASE`, `DB_SSLMODE` | `db`, `5432`, `kollaruma`, `prefer` | Alamat database |
| `DB_USERNAME`, `DB_PASSWORD` | `kollaruma_app` | Akun halaman web |
| `DB_OWNER_USERNAME`, `DB_OWNER_PASSWORD` | `kollaruma_owner` | Akun pemilik tabel, hanya untuk migrasi |
| `DB_WORKER_USERNAME`, `DB_WORKER_PASSWORD` | `kollaruma_worker` | Akun proses harian |
| `DB_ROOT_PASSWORD` | | Admin PostgreSQL bawaan |
| `BACKUP_PASSWORD`, `BACKUP_DIR`, `BACKUP_TIME`, `BACKUP_KEEP_DAYS` | `./backup`, `02:00`, `14` | Backup harian |
| `OLD_DB_*` | | Database MariaDB lama, hanya untuk `finance:pindah` |
| `FINANCE_CURRENCY_SYMBOL`, `FINANCE_DECIMALS` | `Rp`, `0` | Simbol dan angka di belakang koma |
| `FINANCE_INFLATION` | `3.5` | Inflasi per tahun (persen), patokan ROE dan ROA serta asumsi awal perhitungan pensiun |
| `FINANCE_SCHEDULE_TIME` | `00:10` | Jam proses harian |
| `PRICE_AUTO` | `true` | `false` bila semua harga investasi mau diisi sendiri |
| `PRICE_TIMES` | `09:30,16:45` | Jam pengambilan harga |
| `PRICE_GOLD_URL`, `PRICE_DIGITAL_GOLD_URL`, `PRICE_STOCK_URL`, `PRICE_CRYPTO_URL` | lihat `.env.example` | Alamat sumber harga. Kosongkan untuk mematikan satu sumber |
| `COINGECKO_API_KEY` | | Kunci demo CoinGecko, opsional |
| `ANALYSIS_AI` | `false` | `true` untuk memunculkan tombol penjelasan AI |
| `ANTHROPIC_API_KEY` | | Kunci API Anthropic, wajib bila AI dinyalakan |
| `ANALYSIS_AI_MODEL`, `ANALYSIS_AI_EFFORT`, `ANALYSIS_AI_TIMEOUT` | `claude-opus-5-6`, `medium`, `60` | Model, tingkat usaha, dan batas tunggu (detik) |
| `FORCE_HTTPS`, `SESSION_SECURE_COOKIE` | `false` | Ubah ke `true` setelah HTTPS aktif |
| `TRUSTED_PROXIES` | `*` | IP reverse proxy. `*` hanya aman selama `APP_BIND=127.0.0.1` |
| `SESSION_LIFETIME` | `10080` | Lama sesi dalam menit |
| `PHP_MEMORY_LIMIT` | `256M` | Batas memori PHP |

Setelah mengubah `.env`, jalankan `docker compose up -d`.

## Mengundang anggota

Buka **Menu > Anggota keluarga > Undang anggota**, isi email, lalu pilih hubungan dan peran. Tautannya berlaku 7 hari, sekali pakai, dan hanya bisa diterima akun dengan email yang sama. Satu pengguna hanya aktif di satu keluarga.

## Investasi dan harga pasar

| Jenis | Harga | Sumber |
| --- | --- | --- |
| Emas Galeri 24, Antam, UBS, Lotus Archi | Otomatis, per berat keping | Daftar [Galeri 24](https://galeri24.co.id/harga-emas) lewat [API komunitas](https://github.com/iamutaki/logam-mulia-api) |
| Tabungan Emas (Tring by Pegadaian) | Otomatis | Pegadaian lewat API yang sama |
| Saham BEI | Otomatis, dari kode saham | Yahoo Finance, bukan layanan resmi dan bisa berhenti sewaktu-waktu |
| Kripto | Otomatis | [CoinGecko](https://www.coingecko.com) |
| Reksa dana, obligasi, usaha, emas merek lain | Diisi sendiri | |
| Deposito dan P2P | Sebesar pokok, bunga dicatat saat diterima | |

- Emas dinilai dengan harga jual kembali, yaitu uang yang diterima bila emas dijual. Emas yang baru dibeli karena itu biasanya langsung terlihat turun.
- Harga juga bisa diambil kapan saja lewat tombol **Perbarui harga** atau `docker compose exec app php artisan finance:prices`. Bila sumber tidak bisa dihubungi, harga terakhir tetap dipakai.
- **Naik turun yang belum dijual tidak masuk laba rugi.** Selisihnya dicatat di ekuitas (akun 3-3100) dan tampil terpisah di bawah surplus bersih. Saat dijual, untung atau ruginya dihitung dari harga jual dikurangi modal rata-rata, lalu masuk laba rugi. Dividen, kupon, dan bunga langsung menjadi pemasukan saat diterima.

## Analisa keuangan

Semua angka dihitung oleh kode di `app/Services/Consultant`, terpisah dari tampilan dan bisa diuji tanpa database.

- **Ambang batas, bobot skor, dan asumsi** ada di satu berkas: [`config/analysis.php`](config/analysis.php). Kalimatnya di `config/analysis_text.php`. Angkanya patokan umum perencanaan keuangan, bukan aturan baku.
- **Rata-rata** memakai paling banyak 3 bulan lengkap terakhir. THR, bonus, dan hadiah dipisah dari pemasukan rutin. Transfer antar rekening tidak dihitung.
- **Data kosong berarti belum diisi, bukan nol.** Rasionya dikeluarkan dari skor dan bobotnya dibagi ulang. Lengkapi di **Analisa keuangan > Data analisa**.
- **Kelompok kategori** (pokok, gaya hidup, premi, sosial) mengikuti kode akun dan bisa diganti di form kategori.
- **Kartu kredit dan paylater** dihitung saat dibelanjakan, jadi pembayaran tagihannya tidak dihitung dua kali. Bunganya memakai perkiraan karena tidak dicatat per rekening.
- **Total nominal saran** tidak melebihi sisa uang bulanan ditambah penghematan yang wajar.

### Penjelasan AI (opsional)

Mati secara bawaan. Untuk menyalakan, buat kunci di [Claude Console](https://platform.claude.com), lalu isi `ANALYSIS_AI=true` dan `ANTHROPIC_API_KEY` di `.env`. Pemakaiannya ditagih Anthropic ke pemilik kunci.

- AI hanya menyusun kalimat. Jawaban yang memuat angka di luar hitungan ditolak dan diganti kalimat berbasis aturan, begitu juga bila koneksi gagal.
- Yang dikirim hanya ringkasan hasil hitungan: skor, rasio, total per kelompok, serta jenis dan sisa utang. Nama orang, rekening, utang, kategori, dan tujuan tidak dikirim.
- Dipanggil dari server saat tombolnya ditekan, paling banyak 6 kali per jam per pengguna. Hasil untuk angka yang sama disimpan 30 hari.
- Model bawaan mewajibkan penyimpanan data 30 hari di sisi Anthropic.

Analisis ini bersifat edukatif dan bukan pengganti nasihat perencana keuangan profesional.

## Berkas SQL

| Berkas | Isi |
| --- | --- |
| [`database/sql/kollaruma.sql`](database/sql/kollaruma.sql) | Semua tabel, tanpa data |
| [`database/sql/kollaruma-demo.sql`](database/sql/kollaruma-demo.sql) | Semua tabel dan data contoh fiktif selama 12 bulan |

Impor manual tidak wajib karena aplikasi membuat tabelnya sendiri. Bila memakai server PostgreSQL sendiri, kosongkan `COMPOSE_PROFILES`, lalu siapkan sekali sebagai admin:

```bash
psql -U postgres -v owner_password=... -v app_password=... -v worker_password=... -f database/access/roles.sql
createdb -U postgres -O kollaruma_owner kollaruma
psql -U postgres -d kollaruma -c "ALTER SCHEMA public OWNER TO kollaruma_owner"
psql -U postgres -d kollaruma -v ON_ERROR_STOP=1 -1 -f database/sql/kollaruma.sql   # opsional
```

Akun demo, semuanya dengan kata sandi `demo-keuangan`: `demo@example.com` (Pemilik), `istri@example.com` (Pengelola), `anak@example.com` (Anak), dan `kakek@example.com` (Pengamat). Jangan pakai data demo di server yang terbuka ke internet.

## Pindah dari versi MariaDB

1. Buat cadangan database lama, dan jangan menghapusnya.
2. Jalankan versi ini dengan database baru yang masih kosong. Kosongkan `ADMIN_EMAIL`, lalu isi `OLD_DB_*`.
3. Periksa dulu tanpa menyimpan, lalu pindahkan:

```bash
docker compose run --rm migrate php artisan finance:pindah --coba
docker compose run --rm migrate php artisan finance:pindah
```

Setiap akun lama menjadi satu keluarga, dan akun pasangan menjadi Pengelola. Jumlah baris dan total nominal setiap tabel dicocokkan. Bila ada yang berbeda atau pemilik sebuah data tidak jelas, prosesnya berhenti dan tidak ada yang tersimpan. Tambahkan `--email-terverifikasi` bila email akun lama tidak perlu diverifikasi ulang.

**Kembali ke versi lama**: database lama hanya dibaca, jadi cukup jalankan lagi kode bertanda `sebelum-multiuser` dengan `.env` lamanya. Catatan yang dibuat setelah pindah tidak ikut kembali.

## Backup dan pemulihan

Layanan `backup` membuat berkas terenkripsi setiap hari, lalu mengujinya dengan memulihkannya ke database sementara. Hasilnya terlihat di `docker compose logs backup`.

```bash
docker compose exec backup bash /backup.sh buat                # backup sekarang
docker compose exec backup bash /backup.sh uji                 # uji backup terakhir
docker compose exec backup bash /backup.sh pulihkan /backup/NAMA.dump.gpg kollaruma_pulih
```

Pemulihan selalu ke database baru, jadi data yang berjalan tidak tertimpa. Setelah diperiksa, ganti `DB_DATABASE` di `.env` dan jalankan `docker compose up -d`. Di server baru, kata sandi `DB_*` boleh berbeda. Berkas `.key.gpg` berisi kunci aplikasi yang diperlukan untuk verifikasi dua langkah; bila server lamanya hilang, buka dengan `gpg -d` dan isikan ke `APP_KEY`.

## Memperbarui

```bash
docker compose exec backup bash /backup.sh buat
git pull && docker compose up -d --build
```

## Pengembangan

Perlu PHP 8.3+, Composer, Node.js 22, dan PostgreSQL 18 yang sudah menjalankan `database/access/roles.sql`.

```bash
composer install && npm install
cp .env.example .env    # sesuaikan DB_*, lalu APP_ENV=local dan APP_DEBUG=true
php artisan key:generate
php artisan migrate --database=owner
php artisan db:seed          # data contoh, opsional
npm run build && php artisan serve
php artisan test             # memakai database "kollaruma_test"
```

| Lokasi | Isi |
| --- | --- |
| `app/Support/Tenant.php` | Identitas pengguna, keluarga, dan pembukuan yang sedang dibuka |
| `app/Support/Access.php` | Izin setiap halaman. Rute yang tidak terdaftar ditolak |
| `database/access` | Akun database dan fungsi aturan akses |
| `app/Services` | Aturan saldo, penyusutan, utang, investasi, dan transaksi rutin |
| `app/Services/CreditBills.php` | Tagihan, pembayaran, dan bunga paylater |
| `app/Services/Accounting` | Bagan akun, jurnal, dan semua laporan |
| `app/Services/Consultant` | Rasio, skor, prioritas, simulasi, dan penjelasan AI |
| `app/Services/Defaults.php` | COA dan peruntukan bawaan untuk akun baru |
| `database/migrations` | Struktur tabel |
| `app/Services/PriceFeed.php` | Pengambilan harga emas, saham, dan kripto |
| `routes/console.php` | Proses harian `finance:daily` dan pengambilan harga `finance:prices` |

Jurnal diturunkan langsung dari transaksi, aset, utang, dan investasi saat laporan dibuka, jadi laporan selalu sama dengan catatannya.

## Batasan

- Pembayaran langganan belum dibuat.
- Harga reksa dana dan obligasi belum diambil otomatis karena tidak ditemukan sumber data resmi yang gratis.
- Saham luar negeri dalam mata uang asing belum didukung.
- Susunan laporan mengikuti bentuk laporan keuangan yang lazim di Indonesia untuk pemakaian pribadi. Laporan ini bukan laporan audit atau laporan pajak.
