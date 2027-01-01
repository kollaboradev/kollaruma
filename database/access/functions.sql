-- Identitas dan izin pengguna yang sedang login. Aplikasi hanya mengirim ID pengguna dari sesi (app.user_id);
-- keluarga, peran, dan izin selalu dihitung database dari keanggotaan yang aktif saat itu juga.
DROP SCHEMA IF EXISTS app CASCADE;
CREATE SCHEMA app;

CREATE FUNCTION app.me() RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT nullif(current_setting('app.user_id', true), '')::uuid $$;

-- Khusus proses harian: keluarga yang sedang dikerjakan.
CREATE FUNCTION app.job_household() RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT nullif(current_setting('app.household_id', true), '')::uuid $$;

CREATE FUNCTION app.hh() RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT household_id FROM household_members WHERE user_id = app.me() AND status = 'active' $$;

CREATE FUNCTION app.is_owner() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT EXISTS (SELECT 1 FROM household_members m JOIN roles r ON r.id = m.role_id
                  WHERE m.user_id = app.me() AND m.status = 'active' AND r.key = 'owner') $$;

-- Tingkat izin: 2 = semua data bersama, 1 = hanya buatannya atau pembukuannya sendiri, 0 = ditolak.
CREATE FUNCTION app.lvl(perm text) RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT CASE WHEN app.is_owner() THEN 2 ELSE coalesce((
       SELECT CASE rp.scope WHEN 'all' THEN 2 ELSE 1 END
       FROM household_members m
       JOIN role_permissions rp ON rp.role_id = m.role_id
       JOIN permissions p ON p.id = rp.permission_id
       WHERE m.user_id = app.me() AND m.status = 'active' AND p.key = perm), 0) END $$;

-- Akun anak yang datanya boleh dilihat pengguna ini. Kosong bila perannya tidak punya izin itu.
CREATE FUNCTION app.kids() RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT CASE WHEN app.lvl('children.view') = 2 THEN coalesce((
       SELECT array_agg(user_id) FROM household_members WHERE household_id = app.hh() AND is_child AND user_id <> app.me()), '{}')
   ELSE '{}'::uuid[] END $$;

CREATE FUNCTION app.mates() RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT coalesce((SELECT array_agg(user_id) FROM household_members WHERE household_id = app.hh()), '{}') $$;

-- Peran ini tidak memberi izin melebihi milik pengguna yang login.
CREATE FUNCTION app.role_within(role uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT EXISTS (SELECT 1 FROM roles WHERE id = role AND household_id = app.hh() AND (key IS DISTINCT FROM 'owner' OR app.is_owner()))
      AND NOT EXISTS (SELECT 1 FROM role_permissions rp JOIN permissions p ON p.id = rp.permission_id
                      WHERE rp.role_id = role AND CASE rp.scope WHEN 'all' THEN 2 ELSE 1 END > app.lvl(p.key)) $$;

-- ── Penjaga kolom yang tidak boleh berubah ──────────────────────────────────────────────────────
CREATE FUNCTION app.lock_identity() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE o jsonb := to_jsonb(old); n jsonb := to_jsonb(new);
BEGIN
    IF n->>'id' IS DISTINCT FROM o->>'id' OR n->>'household_id' IS DISTINCT FROM o->>'household_id' OR n->>'private_to' IS DISTINCT FROM o->>'private_to' THEN
        RAISE EXCEPTION 'id, household_id, dan private_to tidak bisa diubah' USING ERRCODE = '42501';
    END IF;
    -- Pembuat hanya dikosongkan saat akunnya dihapus.
    IF n->>'created_by' IS NOT NULL AND n->>'created_by' IS DISTINCT FROM o->>'created_by' THEN
        RAISE EXCEPTION 'created_by tidak bisa diubah' USING ERRCODE = '42501';
    END IF;
    RETURN new;
END $$;

-- Rekening yang dipakai harus dari pembukuan yang sama: data bersama memakai rekening bersama, data pribadi memakai rekening pribadinya.
-- Argumen: nama tabel induk (atau '-'), kolom induk, lalu kolom-kolom rekening.
CREATE FUNCTION app.same_book() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE n jsonb := to_jsonb(new); book uuid; other uuid; i int; found_row boolean;
BEGIN
    IF tg_argv[0] = '-' THEN
        book := (n->>'private_to')::uuid;
    ELSE
        EXECUTE format('SELECT private_to FROM %I WHERE id = $1 AND household_id = $2', tg_argv[0]) INTO book USING (n->>tg_argv[1])::uuid, new.household_id;
    END IF;
    FOR i IN 2 .. tg_nargs - 1 LOOP
        IF n->>tg_argv[i] IS NOT NULL THEN
            SELECT private_to, true INTO other, found_row FROM accounts WHERE id = (n->>tg_argv[i])::uuid AND household_id = new.household_id;
            IF found_row IS NOT TRUE OR other IS DISTINCT FROM book THEN
                RAISE EXCEPTION 'Rekening tidak ditemukan di pembukuan ini' USING ERRCODE = '42501';
            END IF;
        END IF;
        found_row := NULL;
    END LOOP;
    RETURN new;
END $$;

-- ── Keanggotaan dan peran ───────────────────────────────────────────────────────────────────────
-- Pemeriksaan untuk perubahan yang dikirim aplikasi. Fungsi resmi di berkas ini berjalan sebagai kollaruma_owner dan memeriksa syaratnya sendiri.
CREATE FUNCTION app.guard_member() RETURNS trigger LANGUAGE plpgsql SET search_path = public, pg_temp AS $$
DECLARE owner_involved boolean;
BEGIN
    IF current_user <> 'kollaruma_app' THEN RETURN new; END IF;
    IF new.user_id <> old.user_id OR new.household_id <> old.household_id OR new.id <> old.id THEN
        RAISE EXCEPTION 'Keanggotaan tidak bisa dipindahkan' USING ERRCODE = '42501';
    END IF;
    -- Orang dewasa tidak bisa dijadikan "anak" supaya data pribadinya terbuka.
    IF new.is_child AND NOT old.is_child THEN
        RAISE EXCEPTION 'Tanda akun anak hanya diberikan lewat undangan' USING ERRCODE = '42501';
    END IF;
    IF (new.is_child <> old.is_child OR new.relationship <> old.relationship) AND app.lvl('members.manage') < 2 THEN
        RAISE EXCEPTION 'Perlu izin kelola anggota' USING ERRCODE = '42501';
    END IF;
    IF old.status = 'removed' AND new.status <> 'removed' THEN
        RAISE EXCEPTION 'Anggota yang sudah dikeluarkan harus diundang lagi' USING ERRCODE = '42501';
    END IF;
    IF (new.role_id <> old.role_id OR new.status <> old.status) AND NOT app.is_owner() THEN
        IF old.user_id = app.me() THEN
            RAISE EXCEPTION 'Peran sendiri tidak bisa diubah' USING ERRCODE = '42501';
        END IF;
        SELECT bool_or(key = 'owner') INTO owner_involved FROM roles WHERE id IN (old.role_id, new.role_id);
        IF owner_involved THEN
            RAISE EXCEPTION 'Hanya Pemilik yang mengatur Pemilik' USING ERRCODE = '42501';
        END IF;
        IF NOT (app.role_within(old.role_id) AND app.role_within(new.role_id)) THEN
            RAISE EXCEPTION 'Peran melebihi izin sendiri' USING ERRCODE = '42501';
        END IF;
    END IF;
    RETURN new;
END $$;

CREATE FUNCTION app.keep_an_owner() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF old.status <> 'active' OR NOT EXISTS (SELECT 1 FROM roles WHERE id = old.role_id AND key = 'owner') THEN RETURN NULL; END IF;
    -- Dua Pemilik yang keluar bersamaan harus bergantian. Tidak berlaku bila keluarganya sendiri yang dihapus.
    PERFORM 1 FROM households WHERE id = old.household_id FOR UPDATE;
    IF FOUND AND NOT EXISTS (SELECT 1 FROM household_members m JOIN roles r ON r.id = m.role_id
                             WHERE m.household_id = old.household_id AND m.status = 'active' AND r.key = 'owner') THEN
        RAISE EXCEPTION 'Keluarga harus punya minimal satu Pemilik aktif' USING ERRCODE = 'KN001';
    END IF;
    RETURN NULL;
END $$;

CREATE FUNCTION app.guard_role_permission() RETURNS trigger LANGUAGE plpgsql SET search_path = public, pg_temp AS $$
DECLARE target uuid := coalesce(new.role_id, old.role_id); perm text;
BEGIN
    IF current_user <> 'kollaruma_app' OR pg_trigger_depth() > 1 THEN RETURN coalesce(new, old); END IF;
    IF EXISTS (SELECT 1 FROM roles WHERE id = target AND key = 'owner') THEN
        RAISE EXCEPTION 'Izin Pemilik selalu penuh' USING ERRCODE = '42501';
    END IF;
    IF NOT app.is_owner() AND EXISTS (SELECT 1 FROM household_members WHERE user_id = app.me() AND status = 'active' AND role_id = target) THEN
        RAISE EXCEPTION 'Izin peran sendiri tidak bisa diubah' USING ERRCODE = '42501';
    END IF;
    IF tg_op <> 'DELETE' THEN
        SELECT key INTO perm FROM permissions WHERE id = new.permission_id;
        IF (CASE new.scope WHEN 'all' THEN 2 ELSE 1 END) > app.lvl(perm) THEN
            RAISE EXCEPTION 'Izin melebihi milik sendiri' USING ERRCODE = '42501';
        END IF;
    END IF;
    RETURN coalesce(new, old);
END $$;

CREATE FUNCTION app.reset_role(role uuid) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    INSERT INTO role_permissions (household_id, role_id, permission_id, scope)
    SELECT r.household_id, r.id, p.id, d.scope
    FROM roles r JOIN default_role_permissions d ON d.role_key = r.key JOIN permissions p ON p.key = d.permission WHERE r.id = role
$$;

CREATE FUNCTION app.create_household(household_name text, my_relationship text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE h uuid; r record; rid uuid; owner_role uuid;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM users WHERE id = app.me() AND email_verified_at IS NOT NULL) THEN
        RAISE EXCEPTION 'Email belum diverifikasi' USING ERRCODE = '42501';
    END IF;
    INSERT INTO households (name, created_at, updated_at) VALUES (household_name, localtimestamp, localtimestamp) RETURNING id INTO h;
    FOR r IN SELECT * FROM (VALUES ('owner', 'Pemilik'), ('manager', 'Pengelola'), ('member', 'Anggota'), ('child', 'Anak'), ('viewer', 'Pengamat')) v(key, name) LOOP
        INSERT INTO roles (household_id, key, name, is_system, created_at, updated_at) VALUES (h, r.key, r.name, true, localtimestamp, localtimestamp) RETURNING id INTO rid;
        PERFORM app.reset_role(rid);
        IF r.key = 'owner' THEN owner_role := rid; END IF;
    END LOOP;
    -- Gagal bila pengguna masih aktif di keluarga lain (index one_household_per_user).
    INSERT INTO household_members (household_id, user_id, role_id, relationship, created_at, updated_at) VALUES (h, app.me(), owner_role, my_relationship, localtimestamp, localtimestamp);
    RETURN h;
END $$;

-- Kembalikan izin peran bawaan ke setelan awal.
CREATE FUNCTION app.restore_role(role uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF NOT app.is_owner() OR NOT EXISTS (SELECT 1 FROM roles WHERE id = role AND household_id = app.hh() AND is_system AND key <> 'owner') THEN
        RAISE EXCEPTION 'Tidak diizinkan' USING ERRCODE = '42501';
    END IF;
    DELETE FROM role_permissions WHERE role_id = role;
    PERFORM app.reset_role(role);
END $$;

-- ── Undangan ────────────────────────────────────────────────────────────────────────────────────
CREATE FUNCTION app.guard_invitation() RETURNS trigger LANGUAGE plpgsql SET search_path = public, pg_temp AS $$
BEGIN
    IF current_user <> 'kollaruma_app' THEN RETURN new; END IF;
    IF tg_op = 'INSERT' THEN
        IF NOT app.role_within(new.role_id) THEN RAISE EXCEPTION 'Peran melebihi izin sendiri' USING ERRCODE = '42501'; END IF;
        IF new.accepted_at IS NOT NULL OR new.expires_at > localtimestamp + interval '8 days' THEN RAISE EXCEPTION 'Undangan tidak sah' USING ERRCODE = '42501'; END IF;
    ELSIF to_jsonb(new) - '{revoked_at,updated_at}'::text[] IS DISTINCT FROM to_jsonb(old) - '{revoked_at,updated_at}'::text[] OR new.revoked_at IS NULL THEN
        RAISE EXCEPTION 'Undangan hanya bisa dibatalkan' USING ERRCODE = '42501';
    END IF;
    RETURN new;
END $$;

-- Keterangan undangan untuk pemegang tautannya. Hash dihitung aplikasi dari token acak.
CREATE FUNCTION app.find_invitation(hash text) RETURNS TABLE (household text, inviter text, email text, role_name text, role_key text, relationship text, state text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT h.name, coalesce(p.full_name, p.nickname), i.email, r.name, r.key, i.relationship,
           CASE WHEN i.accepted_at IS NOT NULL THEN 'used' WHEN i.revoked_at IS NOT NULL OR h.delete_at IS NOT NULL THEN 'revoked' WHEN i.expires_at <= localtimestamp THEN 'expired' ELSE 'open' END
    FROM invitations i JOIN households h ON h.id = i.household_id JOIN roles r ON r.id = i.role_id LEFT JOIN profiles p ON p.id = i.invited_by
    WHERE i.token_hash = hash
$$;

CREATE FUNCTION app.accept_invitation(hash text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE i invitations; u users; r roles; child boolean;
BEGIN
    SELECT * INTO u FROM users WHERE id = app.me();
    SELECT * INTO i FROM invitations WHERE token_hash = hash FOR UPDATE;
    IF u.id IS NULL OR i.id IS NULL THEN RETURN 'missing'; END IF;
    IF i.accepted_at IS NOT NULL THEN RETURN 'used'; END IF;
    IF i.revoked_at IS NOT NULL OR EXISTS (SELECT 1 FROM households WHERE id = i.household_id AND delete_at IS NOT NULL) THEN RETURN 'revoked'; END IF;
    -- Undangan dari orang yang sudah tidak aktif di keluarga ini ikut gugur.
    IF NOT EXISTS (SELECT 1 FROM household_members WHERE household_id = i.household_id AND user_id = i.invited_by AND status = 'active') THEN RETURN 'revoked'; END IF;
    IF i.expires_at <= localtimestamp THEN RETURN 'expired'; END IF;
    IF lower(u.email) <> lower(i.email) THEN RETURN 'email'; END IF;
    IF u.email_verified_at IS NULL THEN RETURN 'unverified'; END IF;
    IF EXISTS (SELECT 1 FROM household_members WHERE user_id = u.id AND status <> 'removed') THEN RETURN 'active'; END IF;
    SELECT * INTO r FROM roles WHERE id = i.role_id;
    child := r.key IS NOT DISTINCT FROM 'child';
    IF child AND i.consent_at IS NULL THEN RETURN 'consent'; END IF;
    INSERT INTO household_members (household_id, user_id, role_id, relationship, is_child, created_at, updated_at)
    VALUES (i.household_id, u.id, i.role_id, i.relationship, child, localtimestamp, localtimestamp)
    ON CONFLICT (household_id, user_id) DO UPDATE SET role_id = excluded.role_id, relationship = excluded.relationship, status = 'active',
        is_child = household_members.is_child AND excluded.is_child, updated_at = localtimestamp;
    UPDATE invitations SET accepted_at = localtimestamp, updated_at = localtimestamp WHERE id = i.id;
    RETURN 'ok';
END $$;

-- ── Akun ────────────────────────────────────────────────────────────────────────────────────────
-- Dipakai halaman masuk, daftar, dan lupa kata sandi, saat belum ada pengguna yang login.
CREATE FUNCTION app.find_user(address text) RETURNS SETOF users LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT * FROM users WHERE email = lower(address) $$;

-- Email anggota hanya untuk yang mengelola atau mengundang anggota.
CREATE FUNCTION app.member_emails() RETURNS TABLE (user_id uuid, email text, verified boolean, two_factor boolean) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS
$$ SELECT u.id, u.email, u.email_verified_at IS NOT NULL, u.two_factor_confirmed_at IS NOT NULL FROM household_members m JOIN users u ON u.id = m.user_id
   WHERE m.household_id = app.hh() AND (app.lvl('members.invite') = 2 OR app.lvl('members.manage') = 2) $$;

-- Keluar dari keluarga atas kemauan sendiri. Pemilik terakhir ditolak oleh guard_member.
CREATE FUNCTION app.leave_household() RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS
$$ UPDATE household_members SET status = 'removed', updated_at = localtimestamp WHERE user_id = app.me() AND status <> 'removed' $$;

-- Hapus isi satu keluarga, atau data pribadi satu orang, dari rincian ke induknya.
CREATE FUNCTION app.wipe(home uuid, person uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['transactions', 'recurring_transactions', 'credit_payments', 'budgets', 'goals', 'debts', 'assets', 'investments', 'accounts'] LOOP
        EXECUTE format('DELETE FROM %I WHERE %I = $1', t, CASE WHEN person IS NULL THEN 'household_id' ELSE 'private_to' END) USING coalesce(person, home);
    END LOOP;
    IF person IS NULL THEN
        SET CONSTRAINTS household_members_role DEFERRED;
        DELETE FROM households WHERE id = home;
        SET CONSTRAINTS household_members_role IMMEDIATE;
    END IF;
END $$;

-- Hapus akun beserta seluruh data pribadinya. Catatan bersama tetap ada tanpa nama pembuat.
-- Keluarga yang tidak punya anggota lain ikut dihapus.
CREATE FUNCTION app.delete_me() RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE h uuid;
BEGIN
    IF app.me() IS NULL THEN RAISE EXCEPTION 'Tidak ada pengguna' USING ERRCODE = '42501'; END IF;
    FOR h IN SELECT household_id FROM household_members m WHERE user_id = app.me() AND status <> 'removed'
             AND NOT EXISTS (SELECT 1 FROM household_members o WHERE o.household_id = m.household_id AND o.user_id <> m.user_id AND o.status <> 'removed') LOOP
        PERFORM app.wipe(h, NULL);
    END LOOP;
    -- Memeriksa Pemilik terakhir dan mencatat kepergiannya sebelum akunnya hilang.
    DELETE FROM household_members WHERE user_id = app.me();
    PERFORM app.wipe(NULL, app.me());
    DELETE FROM users WHERE id = app.me();
END $$;

-- Jumlah saldo rekening pribadi yang pemiliknya mengizinkan "totalnya saja". Tanpa nama dan rincian.
CREATE FUNCTION app.shared_private_total() RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT CASE WHEN app.lvl('accounts.view') = 2 THEN (
        SELECT sum(a.opening_balance
            + coalesce((SELECT sum(CASE WHEN t.type IN ('income', 'capital_in') THEN t.amount ELSE -t.amount END) FROM transactions t WHERE t.account_id = a.id), 0)
            + coalesce((SELECT sum(t.amount) FROM transactions t WHERE t.to_account_id = a.id AND t.type = 'transfer'), 0))
        FROM accounts a JOIN household_members m ON m.household_id = a.household_id AND m.user_id = a.private_to AND m.status = 'active'
        WHERE a.household_id = app.hh() AND a.share_total) END
$$;

-- Hapus keluarga yang masa tenggang 30 harinya sudah lewat. Hanya untuk proses harian.
CREATE FUNCTION app.purge_households() RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE h uuid; n int := 0;
BEGIN
    FOR h IN SELECT id FROM households WHERE delete_at <= localtimestamp LOOP
        PERFORM app.wipe(h, NULL);
        n := n + 1;
    END LOOP;
    RETURN n;
END $$;

-- ── Riwayat aktivitas ───────────────────────────────────────────────────────────────────────────
-- Dicatat database, jadi tidak bisa dilewati atau diubah aplikasi. Tanpa nominal.
CREATE FUNCTION app.log(what text, about text) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS
$$ INSERT INTO audit_logs (household_id, actor_id, action, target, created_at) SELECT app.hh(), app.me(), left(what, 40), left(about, 190), localtimestamp WHERE app.hh() IS NOT NULL $$;

CREATE FUNCTION app.audit() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
    n jsonb := CASE WHEN tg_op = 'DELETE' THEN to_jsonb(old) ELSE to_jsonb(new) END;
    derived text[] := '{updated_at,current_value,balance,quantity,avg_cost,current_price,priced_at,store_price,price_source,next_date,runs}';
    label text;
BEGIN
    -- Hapus beruntun, catatan turunan, dan isi awal keluarga baru tidak dicatat satu per satu.
    IF pg_trigger_depth() > 1 OR (n->>'source_type') IS NOT NULL THEN RETURN NULL; END IF;
    -- Isi keluarga atau data pribadi dari akun yang sedang dihapus.
    IF NOT EXISTS (SELECT 1 FROM households WHERE id = (n->>'household_id')::uuid) THEN RETURN NULL; END IF;
    IF app.me() IS NOT NULL AND NOT EXISTS (SELECT 1 FROM users WHERE id = app.me()) THEN RETURN NULL; END IF;
    IF tg_op = 'INSERT' AND tg_table_name IN ('categories', 'beneficiaries')
        AND EXISTS (SELECT 1 FROM households WHERE id = (n->>'household_id')::uuid AND created_at > localtimestamp - interval '1 minute') THEN RETURN NULL; END IF;
    IF tg_op = 'UPDATE' AND to_jsonb(new) - derived = to_jsonb(old) - derived THEN RETURN NULL; END IF;
    IF tg_table_name = 'household_members' THEN
        SELECT coalesce(p.full_name, p.nickname, 'Anggota') || CASE WHEN tg_op = 'UPDATE' AND new.role_id <> old.role_id THEN ' menjadi ' || r.name ELSE '' END
        INTO label FROM roles r LEFT JOIN profiles p ON p.id = (n->>'user_id')::uuid WHERE r.id = (n->>'role_id')::uuid;
        IF tg_op = 'UPDATE' AND new.status <> old.status THEN
            INSERT INTO audit_logs (household_id, actor_id, action, target, created_at) VALUES (new.household_id, app.me(), 'household_members.' || new.status, left(label, 190), localtimestamp);
            RETURN NULL;
        END IF;
    ELSIF tg_table_name = 'role_permissions' THEN
        SELECT name INTO label FROM roles WHERE id = (n->>'role_id')::uuid;
        -- Satu kali simpan izin cukup satu baris.
        IF label IS NULL OR EXISTS (SELECT 1 FROM audit_logs WHERE household_id = (n->>'household_id')::uuid AND action = 'role_permissions.update' AND target = label AND created_at > localtimestamp - interval '5 seconds') THEN RETURN NULL; END IF;
        INSERT INTO audit_logs (household_id, actor_id, action, target, created_at) VALUES ((n->>'household_id')::uuid, app.me(), 'role_permissions.update', label, localtimestamp);
        RETURN NULL;
    ELSE
        label := coalesce(n->>'name', n->>'description', n->>'email');
    END IF;
    INSERT INTO audit_logs (household_id, actor_id, private_to, action, target, created_at)
    VALUES ((n->>'household_id')::uuid, app.me(), (n->>'private_to')::uuid, tg_table_name || '.' || lower(tg_op), left(label, 190), localtimestamp);
    RETURN NULL;
END $$;
