-- Dijalankan sekali oleh admin server database (superuser), sebelum migrasi pertama.
-- Contoh: psql -U postgres -v owner_password=... -v app_password=... -v worker_password=... -f database/access/roles.sql
--
-- kollaruma_owner  : pemilik tabel, hanya dipakai saat migrasi dan backup.
-- kollaruma_app    : dipakai aplikasi web. Tidak memiliki tabel dan tunduk pada Row Level Security.
-- kollaruma_worker : dipakai proses harian. Hanya melihat satu keluarga yang sedang dikerjakan.
SELECT format('CREATE ROLE %I LOGIN NOSUPERUSER NOBYPASSRLS NOCREATEROLE NOCREATEDB', r)
FROM unnest(ARRAY['kollaruma_owner', 'kollaruma_app', 'kollaruma_worker']) r
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) \gexec
ALTER ROLE kollaruma_owner PASSWORD :'owner_password';
ALTER ROLE kollaruma_app PASSWORD :'app_password';
ALTER ROLE kollaruma_worker PASSWORD :'worker_password';
