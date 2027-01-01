# Pemisahan data, peran, dan keamanan

## Batas antar pelanggan

Satu keluarga adalah satu pelanggan. Pemisahannya dijalankan PostgreSQL, bukan hanya oleh tampilan.

| Akun database | Dipakai oleh | Kemampuan |
| --- | --- | --- |
| `kollaruma_app` | Halaman web | Tunduk pada Row Level Security. Tidak memiliki tabel dan tidak bisa mematikan aturannya |
| `kollaruma_worker` | Proses harian | Hanya melihat satu keluarga yang sedang dikerjakan |
| `kollaruma_owner` | Layanan `migrate` | Mengubah struktur tabel. Kata sandinya tidak diberikan ke halaman web |
| `postgres` | PostgreSQL dan backup | Admin server database |

- Semua tabel keluarga memakai `FORCE ROW LEVEL SECURITY` dengan aturan terpisah untuk SELECT, INSERT, UPDATE, dan DELETE, termasuk `WITH CHECK`. Tanpa identitas pengguna, tidak ada satu baris pun yang terlihat.
- Aplikasi hanya mengirim ID pengguna dari sesi login. Database sendiri yang mencari keluarga, peran, dan izinnya, jadi nilai dari browser tidak dipakai dan perubahan peran langsung berlaku.
- Relasi memakai composite foreign key `(household_id, id)`, jadi transaksi tidak bisa memakai rekening atau kategori keluarga lain.
- `household_id`, pembuat, dan kepemilikan pribadi tidak bisa diubah setelah data dibuat.
- ID data keluarga lain menghasilkan halaman "tidak ditemukan".
- Tabel tanpa aturan keluarga: `migrations`, `market_prices` (harga pasar umum), `cache`, `sessions`, `password_reset_tokens`, dan tabel antrean bawaan Laravel. Isi sesi dienkripsi.

Aturannya ada di [`database/access/functions.sql`](../database/access/functions.sql) dan migrasi `create_access_rules`. Akun databasenya dibuat oleh [`database/access/roles.sql`](../database/access/roles.sql).

## Peran bawaan

"miliknya" berarti hanya data yang dibuatnya sendiri. Untuk Anak, yang terlihat hanya pembukuannya sendiri. Pemilik bisa mengubah izin setiap peran selain Pemilik dan membuat peran baru di **Peran dan izin**.

| Izin | Pemilik | Pengelola | Anggota | Anak | Pengamat |
| --- | --- | --- | --- | --- | --- |
| Lihat transaksi | ya | ya | ya | miliknya | ya |
| Tambah transaksi | ya | ya | ya | miliknya | - |
| Ubah transaksi | ya | ya | miliknya | miliknya | - |
| Hapus transaksi | ya | ya | miliknya | miliknya | - |
| Lihat rekening dan kategori | ya | ya | ya | miliknya | ya |
| Tambah rekening dan kategori | ya | ya | - | - | - |
| Ubah rekening dan kategori | ya | ya | - | - | - |
| Hapus rekening dan kategori | ya | ya | - | - | - |
| Lihat anggaran | ya | ya | ya | - | ya |
| Tambah anggaran | ya | ya | - | - | - |
| Ubah anggaran | ya | ya | - | - | - |
| Hapus anggaran | ya | ya | - | - | - |
| Lihat utang dan piutang | ya | ya | ya | - | ya |
| Tambah utang dan piutang | ya | ya | - | - | - |
| Ubah utang dan piutang | ya | ya | - | - | - |
| Hapus utang dan piutang | ya | ya | - | - | - |
| Lihat aset dan investasi | ya | ya | ya | - | ya |
| Tambah aset dan investasi | ya | ya | - | - | - |
| Ubah aset dan investasi | ya | ya | - | - | - |
| Hapus aset dan investasi | ya | ya | - | - | - |
| Lihat tujuan keuangan | ya | ya | ya | miliknya | ya |
| Tambah tujuan keuangan | ya | ya | ya | miliknya | - |
| Ubah tujuan keuangan | ya | ya | miliknya | miliknya | - |
| Hapus tujuan keuangan | ya | ya | miliknya | miliknya | - |
| Lihat analisa keuangan dan laporan | ya | ya | ya | - | ya |
| Ekspor data bersama | ya | ya | - | - | - |
| Undang anggota | ya | ya | - | - | - |
| Kelola anggota | ya | - | - | - | - |
| Kelola peran | ya | - | - | - | - |
| Lihat data anak | ya | ya | - | - | - |
| Punya rekening dan data pribadi | ya | ya | ya | - | - |
| Lihat aktivitas semua anggota | ya | ya | - | - | - |
| Ubah data atau hapus keluarga | ya | - | - | - | - |
| Kelola langganan | ya | - | - | - | - |

Izin yang tidak diberikan berarti ditolak. Tidak ada yang bisa memberi izin melebihi miliknya, hanya Pemilik yang bisa menunjuk Pemilik lain, dan Pemilik aktif terakhir tidak bisa keluar atau diturunkan. "Kelola langganan" sudah disiapkan sebagai izin, tetapi pembayaran langganan belum dibuat.

## Privasi dalam keluarga

- Rekening bertanda Bersama atau Pribadi. Rekening pribadi orang dewasa hanya terlihat oleh pemiliknya, termasuk tidak terlihat oleh Pemilik keluarga.
- Data pribadi tidak masuk total keluarga, kecuali pemiliknya mengizinkan totalnya saja.
- Pemindahan uang ke rekening pribadi tercatat di sisi keluarga sebagai "Dana ke rekening pribadi", tanpa nama rekening tujuannya.
- Pemilik dan Pengelola bisa melihat data Anak. Anak diberi tahu tentang hal ini di berandanya.

## Pengujian

`php artisan test` memakai akun database biasa, bukan admin. Keluarga A dan B dibuat dengan semua peran.

| Yang dibuktikan | Berkas uji |
| --- | --- |
| Data, halaman, ekspor, pencarian, analisa, dan relasi tidak menyeberang keluarga | `IsolationTest` |
| Setiap peran, kenaikan peran, pencabutan akses, dan Pemilik terakhir | `RoleTest` |
| Rekening pribadi, total, analisa, data anak, dan ganti akun di satu perangkat | `PrivacyTest` |
| Pendaftaran, undangan, kata sandi, verifikasi dua langkah, dan penghapusan akun | `AccountTest` |
| Proses harian per keluarga dan penghapusan setelah masa tenggang | `WorkerTest` |

Realtime dan file upload terpisah tidak ada di aplikasi ini. Foto profil dan logo rekening disimpan di database dengan aturan yang sama.

## Risiko yang tersisa

1. **Orang yang memegang server bisa membaca database.** Aplikasi tidak punya halaman admin yang membuka data pelanggan, tetapi akses root ke server tetap harus dibatasi. Enkripsi disk harus diaktifkan di server.
2. **Database mempercayai ID pengguna yang dikirim aplikasi.** Bila kode aplikasi di server diambil alih, penyerang bisa menyamar sebagai pengguna lain. Karena itu pembaruan sistem dan pustaka perlu rutin.
3. **Uji otomatis tidak menggantikan pengujian keamanan oleh pihak luar.** Lakukan sebelum menerima pelanggan berbayar.
4. **Anggota tetap bisa menyalin data yang boleh ia lihat** sebelum aksesnya dicabut.
5. **Kunci backup yang hilang membuat backup tidak bisa dibuka.** Simpan `BACKUP_PASSWORD` di luar server, dan salin folder backup ke tempat lain secara rutin.
6. **Verifikasi dua langkah dianjurkan, belum diwajibkan**, termasuk untuk Pemilik.
7. **Persetujuan orang tua untuk akun anak** dicatat lewat undangan dari orang tua. Kebijakan privasi dan syarat layanan sesuai UU Pelindungan Data Pribadi perlu disiapkan pengelola layanan.
