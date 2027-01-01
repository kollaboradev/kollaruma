--
-- PostgreSQL database dump
--



SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: app; Type: SCHEMA; Schema: -; Owner: kollaruma_owner
--

CREATE SCHEMA app;


ALTER SCHEMA app OWNER TO kollaruma_owner;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: kollaruma_owner
--

-- *not* creating schema, since initdb creates it


ALTER SCHEMA public OWNER TO kollaruma_owner;

--
-- Name: accept_invitation(text); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.accept_invitation(hash text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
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


ALTER FUNCTION app.accept_invitation(hash text) OWNER TO kollaruma_owner;

--
-- Name: audit(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.audit() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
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


ALTER FUNCTION app.audit() OWNER TO kollaruma_owner;

--
-- Name: create_household(text, text); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.create_household(household_name text, my_relationship text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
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


ALTER FUNCTION app.create_household(household_name text, my_relationship text) OWNER TO kollaruma_owner;

--
-- Name: delete_me(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.delete_me() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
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


ALTER FUNCTION app.delete_me() OWNER TO kollaruma_owner;

--
-- Name: find_invitation(text); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.find_invitation(hash text) RETURNS TABLE(household text, inviter text, email text, role_name text, role_key text, relationship text, state text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT h.name, coalesce(p.full_name, p.nickname), i.email, r.name, r.key, i.relationship,
           CASE WHEN i.accepted_at IS NOT NULL THEN 'used' WHEN i.revoked_at IS NOT NULL OR h.delete_at IS NOT NULL THEN 'revoked' WHEN i.expires_at <= localtimestamp THEN 'expired' ELSE 'open' END
    FROM invitations i JOIN households h ON h.id = i.household_id JOIN roles r ON r.id = i.role_id LEFT JOIN profiles p ON p.id = i.invited_by
    WHERE i.token_hash = hash
$$;


ALTER FUNCTION app.find_invitation(hash text) OWNER TO kollaruma_owner;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: users; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.users (
    id uuid NOT NULL,
    email character varying(190) NOT NULL,
    email_verified_at timestamp(0) without time zone,
    password character varying(255) NOT NULL,
    two_factor_secret text,
    two_factor_recovery_codes text,
    two_factor_confirmed_at timestamp(0) without time zone,
    remember_token character varying(100),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.users FORCE ROW LEVEL SECURITY;


ALTER TABLE public.users OWNER TO kollaruma_owner;

--
-- Name: find_user(text); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.find_user(address text) RETURNS SETOF public.users
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ SELECT * FROM users WHERE email = lower(address) $$;


ALTER FUNCTION app.find_user(address text) OWNER TO kollaruma_owner;

--
-- Name: guard_invitation(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.guard_invitation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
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


ALTER FUNCTION app.guard_invitation() OWNER TO kollaruma_owner;

--
-- Name: guard_member(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.guard_member() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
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


ALTER FUNCTION app.guard_member() OWNER TO kollaruma_owner;

--
-- Name: guard_role_permission(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.guard_role_permission() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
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


ALTER FUNCTION app.guard_role_permission() OWNER TO kollaruma_owner;

--
-- Name: hh(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.hh() RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ SELECT household_id FROM household_members WHERE user_id = app.me() AND status = 'active' $$;


ALTER FUNCTION app.hh() OWNER TO kollaruma_owner;

--
-- Name: is_owner(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.is_owner() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ SELECT EXISTS (SELECT 1 FROM household_members m JOIN roles r ON r.id = m.role_id
                  WHERE m.user_id = app.me() AND m.status = 'active' AND r.key = 'owner') $$;


ALTER FUNCTION app.is_owner() OWNER TO kollaruma_owner;

--
-- Name: job_household(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.job_household() RETURNS uuid
    LANGUAGE sql STABLE
    AS $$ SELECT nullif(current_setting('app.household_id', true), '')::uuid $$;


ALTER FUNCTION app.job_household() OWNER TO kollaruma_owner;

--
-- Name: keep_an_owner(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.keep_an_owner() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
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


ALTER FUNCTION app.keep_an_owner() OWNER TO kollaruma_owner;

--
-- Name: kids(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.kids() RETURNS uuid[]
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ SELECT CASE WHEN app.lvl('children.view') = 2 THEN coalesce((
       SELECT array_agg(user_id) FROM household_members WHERE household_id = app.hh() AND is_child AND user_id <> app.me()), '{}')
   ELSE '{}'::uuid[] END $$;


ALTER FUNCTION app.kids() OWNER TO kollaruma_owner;

--
-- Name: leave_household(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.leave_household() RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ UPDATE household_members SET status = 'removed', updated_at = localtimestamp WHERE user_id = app.me() AND status <> 'removed' $$;


ALTER FUNCTION app.leave_household() OWNER TO kollaruma_owner;

--
-- Name: lock_identity(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.lock_identity() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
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


ALTER FUNCTION app.lock_identity() OWNER TO kollaruma_owner;

--
-- Name: log(text, text); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.log(what text, about text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ INSERT INTO audit_logs (household_id, actor_id, action, target, created_at) SELECT app.hh(), app.me(), left(what, 40), left(about, 190), localtimestamp WHERE app.hh() IS NOT NULL $$;


ALTER FUNCTION app.log(what text, about text) OWNER TO kollaruma_owner;

--
-- Name: lvl(text); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.lvl(perm text) RETURNS integer
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ SELECT CASE WHEN app.is_owner() THEN 2 ELSE coalesce((
       SELECT CASE rp.scope WHEN 'all' THEN 2 ELSE 1 END
       FROM household_members m
       JOIN role_permissions rp ON rp.role_id = m.role_id
       JOIN permissions p ON p.id = rp.permission_id
       WHERE m.user_id = app.me() AND m.status = 'active' AND p.key = perm), 0) END $$;


ALTER FUNCTION app.lvl(perm text) OWNER TO kollaruma_owner;

--
-- Name: mates(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.mates() RETURNS uuid[]
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ SELECT coalesce((SELECT array_agg(user_id) FROM household_members WHERE household_id = app.hh()), '{}') $$;


ALTER FUNCTION app.mates() OWNER TO kollaruma_owner;

--
-- Name: me(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.me() RETURNS uuid
    LANGUAGE sql STABLE
    AS $$ SELECT nullif(current_setting('app.user_id', true), '')::uuid $$;


ALTER FUNCTION app.me() OWNER TO kollaruma_owner;

--
-- Name: member_emails(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.member_emails() RETURNS TABLE(user_id uuid, email text, verified boolean, two_factor boolean)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ SELECT u.id, u.email, u.email_verified_at IS NOT NULL, u.two_factor_confirmed_at IS NOT NULL FROM household_members m JOIN users u ON u.id = m.user_id
   WHERE m.household_id = app.hh() AND (app.lvl('members.invite') = 2 OR app.lvl('members.manage') = 2) $$;


ALTER FUNCTION app.member_emails() OWNER TO kollaruma_owner;

--
-- Name: purge_households(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.purge_households() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE h uuid; n int := 0;
BEGIN
    FOR h IN SELECT id FROM households WHERE delete_at <= localtimestamp LOOP
        PERFORM app.wipe(h, NULL);
        n := n + 1;
    END LOOP;
    RETURN n;
END $$;


ALTER FUNCTION app.purge_households() OWNER TO kollaruma_owner;

--
-- Name: reset_role(uuid); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.reset_role(role uuid) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    INSERT INTO role_permissions (household_id, role_id, permission_id, scope)
    SELECT r.household_id, r.id, p.id, d.scope
    FROM roles r JOIN default_role_permissions d ON d.role_key = r.key JOIN permissions p ON p.key = d.permission WHERE r.id = role
$$;


ALTER FUNCTION app.reset_role(role uuid) OWNER TO kollaruma_owner;

--
-- Name: restore_role(uuid); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.restore_role(role uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
    IF NOT app.is_owner() OR NOT EXISTS (SELECT 1 FROM roles WHERE id = role AND household_id = app.hh() AND is_system AND key <> 'owner') THEN
        RAISE EXCEPTION 'Tidak diizinkan' USING ERRCODE = '42501';
    END IF;
    DELETE FROM role_permissions WHERE role_id = role;
    PERFORM app.reset_role(role);
END $$;


ALTER FUNCTION app.restore_role(role uuid) OWNER TO kollaruma_owner;

--
-- Name: role_within(uuid); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.role_within(role uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$ SELECT EXISTS (SELECT 1 FROM roles WHERE id = role AND household_id = app.hh() AND (key IS DISTINCT FROM 'owner' OR app.is_owner()))
      AND NOT EXISTS (SELECT 1 FROM role_permissions rp JOIN permissions p ON p.id = rp.permission_id
                      WHERE rp.role_id = role AND CASE rp.scope WHEN 'all' THEN 2 ELSE 1 END > app.lvl(p.key)) $$;


ALTER FUNCTION app.role_within(role uuid) OWNER TO kollaruma_owner;

--
-- Name: same_book(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.same_book() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $_$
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
END $_$;


ALTER FUNCTION app.same_book() OWNER TO kollaruma_owner;

--
-- Name: shared_private_total(); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.shared_private_total() RETURNS numeric
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
    SELECT CASE WHEN app.lvl('accounts.view') = 2 THEN (
        SELECT sum(a.opening_balance
            + coalesce((SELECT sum(CASE WHEN t.type IN ('income', 'capital_in') THEN t.amount ELSE -t.amount END) FROM transactions t WHERE t.account_id = a.id), 0)
            + coalesce((SELECT sum(t.amount) FROM transactions t WHERE t.to_account_id = a.id AND t.type = 'transfer'), 0))
        FROM accounts a JOIN household_members m ON m.household_id = a.household_id AND m.user_id = a.private_to AND m.status = 'active'
        WHERE a.household_id = app.hh() AND a.share_total) END
$$;


ALTER FUNCTION app.shared_private_total() OWNER TO kollaruma_owner;

--
-- Name: wipe(uuid, uuid); Type: FUNCTION; Schema: app; Owner: kollaruma_owner
--

CREATE FUNCTION app.wipe(home uuid, person uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $_$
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
END $_$;


ALTER FUNCTION app.wipe(home uuid, person uuid) OWNER TO kollaruma_owner;

--
-- Name: accounts; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.accounts (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    name character varying(80) NOT NULL,
    type character varying(255) NOT NULL,
    institution character varying(80),
    logo text,
    opening_balance numeric(18,2) DEFAULT '0'::numeric NOT NULL,
    share_total boolean DEFAULT false NOT NULL,
    is_archived boolean DEFAULT false NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT accounts_type_check CHECK (((type)::text = ANY ((ARRAY['bank'::character varying, 'ewallet'::character varying, 'cash'::character varying, 'savings'::character varying, 'credit'::character varying])::text[])))
);

ALTER TABLE ONLY public.accounts FORCE ROW LEVEL SECURITY;


ALTER TABLE public.accounts OWNER TO kollaruma_owner;

--
-- Name: asset_depreciations; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.asset_depreciations (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    asset_id uuid NOT NULL,
    sequence smallint NOT NULL,
    date date NOT NULL,
    amount numeric(18,2) NOT NULL,
    book_value numeric(18,2) NOT NULL
);

ALTER TABLE ONLY public.asset_depreciations FORCE ROW LEVEL SECURITY;


ALTER TABLE public.asset_depreciations OWNER TO kollaruma_owner;

--
-- Name: asset_valuations; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.asset_valuations (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    asset_id uuid NOT NULL,
    date date NOT NULL,
    value numeric(18,2) NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.asset_valuations FORCE ROW LEVEL SECURITY;


ALTER TABLE public.asset_valuations OWNER TO kollaruma_owner;

--
-- Name: assets; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.assets (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    name character varying(120) NOT NULL,
    type character varying(255) NOT NULL,
    acquired_at date NOT NULL,
    cost numeric(18,2) NOT NULL,
    salvage_value numeric(18,2) DEFAULT '0'::numeric NOT NULL,
    method character varying(255) DEFAULT 'straight_line'::character varying NOT NULL,
    useful_life_months smallint,
    current_value numeric(18,2) NOT NULL,
    account_id uuid,
    sold_at date,
    sold_price numeric(18,2),
    note character varying(190),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT assets_method_check CHECK (((method)::text = ANY ((ARRAY['none'::character varying, 'straight_line'::character varying, 'declining_balance'::character varying])::text[]))),
    CONSTRAINT assets_type_check CHECK (((type)::text = ANY ((ARRAY['property'::character varying, 'vehicle'::character varying, 'equipment'::character varying, 'electronics'::character varying, 'personal'::character varying, 'other'::character varying])::text[])))
);

ALTER TABLE ONLY public.assets FORCE ROW LEVEL SECURITY;


ALTER TABLE public.assets OWNER TO kollaruma_owner;

--
-- Name: audit_logs; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.audit_logs (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    actor_id uuid,
    private_to uuid,
    action character varying(40) NOT NULL,
    target character varying(190),
    created_at timestamp(0) without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

ALTER TABLE ONLY public.audit_logs FORCE ROW LEVEL SECURITY;


ALTER TABLE public.audit_logs OWNER TO kollaruma_owner;

--
-- Name: beneficiaries; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.beneficiaries (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    name character varying(80) NOT NULL,
    icon character varying(40) DEFAULT 'user'::character varying NOT NULL,
    is_archived boolean DEFAULT false NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.beneficiaries FORCE ROW LEVEL SECURITY;


ALTER TABLE public.beneficiaries OWNER TO kollaruma_owner;

--
-- Name: budgets; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.budgets (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    category_id uuid NOT NULL,
    period date NOT NULL,
    amount numeric(18,2) NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.budgets FORCE ROW LEVEL SECURITY;


ALTER TABLE public.budgets OWNER TO kollaruma_owner;

--
-- Name: cache; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.cache (
    key character varying(255) NOT NULL,
    value text NOT NULL,
    expiration bigint NOT NULL
);


ALTER TABLE public.cache OWNER TO kollaruma_owner;

--
-- Name: cache_locks; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.cache_locks (
    key character varying(255) NOT NULL,
    owner character varying(255) NOT NULL,
    expiration bigint NOT NULL
);


ALTER TABLE public.cache_locks OWNER TO kollaruma_owner;

--
-- Name: categories; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.categories (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    parent_id uuid,
    beneficiary_id uuid,
    type character varying(255) NOT NULL,
    code character varying(10) NOT NULL,
    name character varying(80) NOT NULL,
    icon character varying(40) DEFAULT 'tag'::character varying NOT NULL,
    system_key character varying(40),
    analysis_class character varying(12),
    is_archived boolean DEFAULT false NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT categories_type_check CHECK (((type)::text = ANY ((ARRAY['income'::character varying, 'expense'::character varying])::text[])))
);

ALTER TABLE ONLY public.categories FORCE ROW LEVEL SECURITY;


ALTER TABLE public.categories OWNER TO kollaruma_owner;

--
-- Name: credit_payments; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.credit_payments (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    account_id uuid NOT NULL,
    from_account_id uuid NOT NULL,
    transaction_id uuid,
    date date NOT NULL,
    principal numeric(18,2) NOT NULL,
    interest numeric(18,2) DEFAULT '0'::numeric NOT NULL,
    note character varying(190),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.credit_payments FORCE ROW LEVEL SECURITY;


ALTER TABLE public.credit_payments OWNER TO kollaruma_owner;

--
-- Name: debt_payments; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.debt_payments (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    debt_id uuid NOT NULL,
    account_id uuid NOT NULL,
    date date NOT NULL,
    principal numeric(18,2) NOT NULL,
    interest numeric(18,2) DEFAULT '0'::numeric NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.debt_payments FORCE ROW LEVEL SECURITY;


ALTER TABLE public.debt_payments OWNER TO kollaruma_owner;

--
-- Name: debts; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.debts (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    direction character varying(255) NOT NULL,
    name character varying(120) NOT NULL,
    counterparty character varying(120),
    type character varying(255) NOT NULL,
    purpose character varying(255) DEFAULT 'consumptive'::character varying NOT NULL,
    start_date date NOT NULL,
    initial_balance numeric(18,2) NOT NULL,
    balance numeric(18,2) NOT NULL,
    apr numeric(7,3) DEFAULT '0'::numeric NOT NULL,
    minimum_payment numeric(18,2) DEFAULT '0'::numeric NOT NULL,
    due_day smallint,
    tenor_months smallint,
    account_id uuid,
    note character varying(190),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT debts_direction_check CHECK (((direction)::text = ANY ((ARRAY['payable'::character varying, 'receivable'::character varying])::text[]))),
    CONSTRAINT debts_purpose_check CHECK (((purpose)::text = ANY ((ARRAY['productive'::character varying, 'consumptive'::character varying])::text[]))),
    CONSTRAINT debts_type_check CHECK (((type)::text = ANY ((ARRAY['mortgage'::character varying, 'vehicle'::character varying, 'business'::character varying, 'unsecured'::character varying, 'personal'::character varying, 'credit_card'::character varying, 'paylater'::character varying, 'other'::character varying, 'online_loan'::character varying])::text[])))
);

ALTER TABLE ONLY public.debts FORCE ROW LEVEL SECURITY;


ALTER TABLE public.debts OWNER TO kollaruma_owner;

--
-- Name: default_role_permissions; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.default_role_permissions (
    role_key character varying(20) NOT NULL,
    permission character varying(40) NOT NULL,
    scope character varying(255) NOT NULL,
    CONSTRAINT default_role_permissions_scope_check CHECK (((scope)::text = ANY ((ARRAY['all'::character varying, 'own'::character varying])::text[])))
);

ALTER TABLE ONLY public.default_role_permissions FORCE ROW LEVEL SECURITY;


ALTER TABLE public.default_role_permissions OWNER TO kollaruma_owner;

--
-- Name: failed_jobs; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.failed_jobs (
    id bigint NOT NULL,
    uuid character varying(255) NOT NULL,
    connection character varying(255) NOT NULL,
    queue character varying(255) NOT NULL,
    payload text NOT NULL,
    exception text NOT NULL,
    failed_at timestamp(0) without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


ALTER TABLE public.failed_jobs OWNER TO kollaruma_owner;

--
-- Name: failed_jobs_id_seq; Type: SEQUENCE; Schema: public; Owner: kollaruma_owner
--

CREATE SEQUENCE public.failed_jobs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.failed_jobs_id_seq OWNER TO kollaruma_owner;

--
-- Name: failed_jobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: kollaruma_owner
--

ALTER SEQUENCE public.failed_jobs_id_seq OWNED BY public.failed_jobs.id;


--
-- Name: family_members; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.family_members (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    beneficiary_id uuid,
    name character varying(120) NOT NULL,
    relation character varying(255) NOT NULL,
    birth_date date,
    occupation character varying(120),
    phone character varying(30),
    note character varying(190),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT family_members_relation_check CHECK (((relation)::text = ANY ((ARRAY['husband'::character varying, 'wife'::character varying, 'child'::character varying, 'parent'::character varying, 'other'::character varying])::text[])))
);

ALTER TABLE ONLY public.family_members FORCE ROW LEVEL SECURITY;


ALTER TABLE public.family_members OWNER TO kollaruma_owner;

--
-- Name: financial_profiles; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.financial_profiles (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    birth_date date,
    marital character varying(255),
    dependants smallint,
    income_type character varying(255),
    retire_age smallint,
    health character varying(255),
    life_cover numeric(18,2),
    no_debt boolean DEFAULT false NOT NULL,
    no_invest boolean DEFAULT false NOT NULL,
    inflation numeric(5,2),
    return_before numeric(5,2),
    return_after numeric(5,2),
    years smallint,
    spending_share numeric(5,2),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT financial_profiles_health_check CHECK (((health)::text = ANY ((ARRAY['none'::character varying, 'bpjs'::character varying, 'private'::character varying, 'both'::character varying])::text[]))),
    CONSTRAINT financial_profiles_income_type_check CHECK (((income_type)::text = ANY ((ARRAY['fixed'::character varying, 'variable'::character varying])::text[]))),
    CONSTRAINT financial_profiles_marital_check CHECK (((marital)::text = ANY ((ARRAY['single'::character varying, 'married'::character varying])::text[])))
);

ALTER TABLE ONLY public.financial_profiles FORCE ROW LEVEL SECURITY;


ALTER TABLE public.financial_profiles OWNER TO kollaruma_owner;

--
-- Name: goal_entries; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.goal_entries (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    goal_id uuid NOT NULL,
    date date NOT NULL,
    amount numeric(18,2) NOT NULL,
    note character varying(190),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.goal_entries FORCE ROW LEVEL SECURITY;


ALTER TABLE public.goal_entries OWNER TO kollaruma_owner;

--
-- Name: goals; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.goals (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    type character varying(255) NOT NULL,
    name character varying(120) NOT NULL,
    target_amount numeric(18,2) NOT NULL,
    target_date date,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT goals_type_check CHECK (((type)::text = ANY ((ARRAY['emergency'::character varying, 'saving'::character varying])::text[])))
);

ALTER TABLE ONLY public.goals FORCE ROW LEVEL SECURITY;


ALTER TABLE public.goals OWNER TO kollaruma_owner;

--
-- Name: household_members; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.household_members (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_id uuid NOT NULL,
    relationship character varying(255) DEFAULT 'other'::character varying NOT NULL,
    status character varying(255) DEFAULT 'active'::character varying NOT NULL,
    is_child boolean DEFAULT false NOT NULL,
    opening_date date,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT household_members_relationship_check CHECK (((relationship)::text = ANY ((ARRAY['husband'::character varying, 'wife'::character varying, 'child'::character varying, 'parent'::character varying, 'other'::character varying])::text[]))),
    CONSTRAINT household_members_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'suspended'::character varying, 'removed'::character varying])::text[])))
);

ALTER TABLE ONLY public.household_members FORCE ROW LEVEL SECURITY;


ALTER TABLE public.household_members OWNER TO kollaruma_owner;

--
-- Name: households; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.households (
    id uuid DEFAULT uuidv7() NOT NULL,
    name character varying(120) NOT NULL,
    address character varying(190),
    city character varying(80),
    phone character varying(30),
    opening_date date,
    delete_at timestamp(0) without time zone,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.households FORCE ROW LEVEL SECURITY;


ALTER TABLE public.households OWNER TO kollaruma_owner;

--
-- Name: investment_prices; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.investment_prices (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    investment_id uuid NOT NULL,
    date date NOT NULL,
    price numeric(22,6) NOT NULL
);

ALTER TABLE ONLY public.investment_prices FORCE ROW LEVEL SECURITY;


ALTER TABLE public.investment_prices OWNER TO kollaruma_owner;

--
-- Name: investment_trades; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.investment_trades (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    investment_id uuid NOT NULL,
    account_id uuid,
    side character varying(255) NOT NULL,
    date date NOT NULL,
    quantity numeric(24,8) NOT NULL,
    price numeric(22,6) NOT NULL,
    fee numeric(18,2) DEFAULT '0'::numeric NOT NULL,
    realized_gain numeric(18,2) DEFAULT '0'::numeric NOT NULL,
    reference character varying(80),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT investment_trades_side_check CHECK (((side)::text = ANY ((ARRAY['buy'::character varying, 'sell'::character varying, 'income'::character varying])::text[])))
);

ALTER TABLE ONLY public.investment_trades FORCE ROW LEVEL SECURITY;


ALTER TABLE public.investment_trades OWNER TO kollaruma_owner;

--
-- Name: investments; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.investments (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    type character varying(255) NOT NULL,
    brand character varying(30),
    code character varying(20),
    unit_weight numeric(12,4),
    kind character varying(30),
    name character varying(120) NOT NULL,
    platform character varying(120),
    manager character varying(120),
    quantity numeric(24,8) DEFAULT '0'::numeric NOT NULL,
    avg_cost numeric(22,6) DEFAULT '0'::numeric NOT NULL,
    current_price numeric(22,6) DEFAULT '0'::numeric NOT NULL,
    priced_at date,
    auto_price boolean DEFAULT true NOT NULL,
    store_price numeric(22,6),
    price_source character varying(60),
    annual_rate numeric(7,3),
    tax_rate numeric(6,3),
    maturity_date date,
    rollover character varying(20),
    note character varying(190),
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT investments_type_check CHECK (((type)::text = ANY ((ARRAY['stock'::character varying, 'mutual_fund'::character varying, 'crypto'::character varying, 'gold'::character varying, 'bond'::character varying, 'deposit'::character varying, 'p2p'::character varying, 'business'::character varying])::text[])))
);

ALTER TABLE ONLY public.investments FORCE ROW LEVEL SECURITY;


ALTER TABLE public.investments OWNER TO kollaruma_owner;

--
-- Name: invitations; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.invitations (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    email character varying(190) NOT NULL,
    role_id uuid NOT NULL,
    relationship character varying(255) DEFAULT 'other'::character varying NOT NULL,
    token_hash character varying(64) NOT NULL,
    expires_at timestamp(0) without time zone NOT NULL,
    accepted_at timestamp(0) without time zone,
    revoked_at timestamp(0) without time zone,
    consent_at timestamp(0) without time zone,
    invited_by uuid,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT invitations_relationship_check CHECK (((relationship)::text = ANY ((ARRAY['husband'::character varying, 'wife'::character varying, 'child'::character varying, 'parent'::character varying, 'other'::character varying])::text[])))
);

ALTER TABLE ONLY public.invitations FORCE ROW LEVEL SECURITY;


ALTER TABLE public.invitations OWNER TO kollaruma_owner;

--
-- Name: job_batches; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.job_batches (
    id character varying(255) NOT NULL,
    name character varying(255) NOT NULL,
    total_jobs integer NOT NULL,
    pending_jobs integer NOT NULL,
    failed_jobs integer NOT NULL,
    failed_job_ids text NOT NULL,
    options text,
    cancelled_at integer,
    created_at integer NOT NULL,
    finished_at integer
);


ALTER TABLE public.job_batches OWNER TO kollaruma_owner;

--
-- Name: jobs; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.jobs (
    id bigint NOT NULL,
    queue character varying(255) NOT NULL,
    payload text NOT NULL,
    attempts smallint NOT NULL,
    reserved_at integer,
    available_at integer NOT NULL,
    created_at integer NOT NULL
);


ALTER TABLE public.jobs OWNER TO kollaruma_owner;

--
-- Name: jobs_id_seq; Type: SEQUENCE; Schema: public; Owner: kollaruma_owner
--

CREATE SEQUENCE public.jobs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.jobs_id_seq OWNER TO kollaruma_owner;

--
-- Name: jobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: kollaruma_owner
--

ALTER SEQUENCE public.jobs_id_seq OWNED BY public.jobs.id;


--
-- Name: ledger_accounts; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.ledger_accounts (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    code character varying(10) NOT NULL,
    name character varying(80) NOT NULL,
    type character varying(10) NOT NULL,
    section character varying(40) NOT NULL,
    parent_code character varying(10),
    opening_balance numeric(18,2) DEFAULT '0'::numeric NOT NULL,
    is_system boolean DEFAULT false NOT NULL,
    is_hidden boolean DEFAULT false NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.ledger_accounts FORCE ROW LEVEL SECURITY;


ALTER TABLE public.ledger_accounts OWNER TO kollaruma_owner;

--
-- Name: market_prices; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.market_prices (
    id uuid DEFAULT uuidv7() NOT NULL,
    kind character varying(10) NOT NULL,
    symbol character varying(40) NOT NULL,
    weight numeric(12,4) DEFAULT '0'::numeric NOT NULL,
    price numeric(22,6) NOT NULL,
    store_price numeric(22,6),
    source character varying(60) NOT NULL,
    date date NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);


ALTER TABLE public.market_prices OWNER TO kollaruma_owner;

--
-- Name: migrations; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.migrations (
    id integer NOT NULL,
    migration character varying(255) NOT NULL,
    batch integer NOT NULL
);


ALTER TABLE public.migrations OWNER TO kollaruma_owner;

--
-- Name: migrations_id_seq; Type: SEQUENCE; Schema: public; Owner: kollaruma_owner
--

CREATE SEQUENCE public.migrations_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.migrations_id_seq OWNER TO kollaruma_owner;

--
-- Name: migrations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: kollaruma_owner
--

ALTER SEQUENCE public.migrations_id_seq OWNED BY public.migrations.id;


--
-- Name: net_worth_snapshots; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.net_worth_snapshots (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    period date NOT NULL,
    accounts numeric(18,2) NOT NULL,
    investments numeric(18,2) NOT NULL,
    assets numeric(18,2) NOT NULL,
    receivables numeric(18,2) NOT NULL,
    debts numeric(18,2) NOT NULL,
    net_worth numeric(18,2) NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.net_worth_snapshots FORCE ROW LEVEL SECURITY;


ALTER TABLE public.net_worth_snapshots OWNER TO kollaruma_owner;

--
-- Name: password_reset_tokens; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.password_reset_tokens (
    email character varying(255) NOT NULL,
    token character varying(255) NOT NULL,
    created_at timestamp(0) without time zone
);


ALTER TABLE public.password_reset_tokens OWNER TO kollaruma_owner;

--
-- Name: permissions; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.permissions (
    id uuid DEFAULT uuidv7() NOT NULL,
    key character varying(40) NOT NULL,
    "position" smallint NOT NULL
);

ALTER TABLE ONLY public.permissions FORCE ROW LEVEL SECURITY;


ALTER TABLE public.permissions OWNER TO kollaruma_owner;

--
-- Name: plan_checks; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.plan_checks (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    key character varying(80) NOT NULL,
    done_by uuid,
    done_at timestamp(0) without time zone NOT NULL
);

ALTER TABLE ONLY public.plan_checks FORCE ROW LEVEL SECURITY;


ALTER TABLE public.plan_checks OWNER TO kollaruma_owner;

--
-- Name: profiles; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.profiles (
    id uuid NOT NULL,
    full_name character varying(120),
    nickname character varying(40),
    avatar_url text,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.profiles FORCE ROW LEVEL SECURITY;


ALTER TABLE public.profiles OWNER TO kollaruma_owner;

--
-- Name: recurring_transactions; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.recurring_transactions (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    type character varying(255) NOT NULL,
    account_id uuid NOT NULL,
    to_account_id uuid,
    category_id uuid,
    beneficiary_id uuid,
    amount numeric(18,2) NOT NULL,
    description character varying(190) NOT NULL,
    frequency character varying(255) NOT NULL,
    start_date date NOT NULL,
    next_date date NOT NULL,
    end_date date,
    runs integer DEFAULT 0 NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT recurring_transactions_frequency_check CHECK (((frequency)::text = ANY ((ARRAY['weekly'::character varying, 'monthly'::character varying, 'yearly'::character varying])::text[]))),
    CONSTRAINT recurring_transactions_type_check CHECK (((type)::text = ANY ((ARRAY['income'::character varying, 'expense'::character varying, 'transfer'::character varying])::text[])))
);

ALTER TABLE ONLY public.recurring_transactions FORCE ROW LEVEL SECURITY;


ALTER TABLE public.recurring_transactions OWNER TO kollaruma_owner;

--
-- Name: role_permissions; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.role_permissions (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    role_id uuid NOT NULL,
    permission_id uuid NOT NULL,
    scope character varying(255) DEFAULT 'all'::character varying NOT NULL,
    CONSTRAINT role_permissions_scope_check CHECK (((scope)::text = ANY ((ARRAY['all'::character varying, 'own'::character varying])::text[])))
);

ALTER TABLE ONLY public.role_permissions FORCE ROW LEVEL SECURITY;


ALTER TABLE public.role_permissions OWNER TO kollaruma_owner;

--
-- Name: roles; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.roles (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    key character varying(20),
    name character varying(60) NOT NULL,
    is_system boolean DEFAULT false NOT NULL,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone
);

ALTER TABLE ONLY public.roles FORCE ROW LEVEL SECURITY;


ALTER TABLE public.roles OWNER TO kollaruma_owner;

--
-- Name: sessions; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.sessions (
    id character varying(255) NOT NULL,
    user_id uuid,
    ip_address character varying(45),
    user_agent text,
    payload text NOT NULL,
    last_activity integer NOT NULL
);


ALTER TABLE public.sessions OWNER TO kollaruma_owner;

--
-- Name: transactions; Type: TABLE; Schema: public; Owner: kollaruma_owner
--

CREATE TABLE public.transactions (
    id uuid DEFAULT uuidv7() NOT NULL,
    household_id uuid NOT NULL,
    created_by uuid,
    private_to uuid,
    date date NOT NULL,
    type character varying(255) NOT NULL,
    account_id uuid NOT NULL,
    to_account_id uuid,
    category_id uuid,
    beneficiary_id uuid,
    amount numeric(18,2) NOT NULL,
    description character varying(190),
    source_type character varying(30),
    source_id uuid,
    created_at timestamp(0) without time zone,
    updated_at timestamp(0) without time zone,
    CONSTRAINT transactions_type_check CHECK (((type)::text = ANY ((ARRAY['income'::character varying, 'expense'::character varying, 'transfer'::character varying, 'capital_in'::character varying, 'capital_out'::character varying])::text[])))
);

ALTER TABLE ONLY public.transactions FORCE ROW LEVEL SECURITY;


ALTER TABLE public.transactions OWNER TO kollaruma_owner;

--
-- Name: failed_jobs id; Type: DEFAULT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.failed_jobs ALTER COLUMN id SET DEFAULT nextval('public.failed_jobs_id_seq'::regclass);


--
-- Name: jobs id; Type: DEFAULT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.jobs ALTER COLUMN id SET DEFAULT nextval('public.jobs_id_seq'::regclass);


--
-- Name: migrations id; Type: DEFAULT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.migrations ALTER COLUMN id SET DEFAULT nextval('public.migrations_id_seq'::regclass);


--
-- Data for Name: accounts; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.accounts (id, household_id, created_by, private_to, name, type, institution, logo, opening_balance, share_total, is_archived, created_at, updated_at) FROM stdin;
01a2d150-f860-7160-b3cc-45a626113557	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	Dompet tunai	cash	\N	\N	750000.00	f	f	2027-01-01 19:54:34	2026-02-01 00:00:00
01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	BCA utama	bank	\N	\N	18500000.00	f	f	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fae5-7dae-9cc4-f7553ece12c3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	Mandiri belanja	bank	\N	\N	4200000.00	f	f	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fae6-7da5-8bb7-a2e93f376839	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	GoPay	ewallet	\N	\N	350000.00	f	f	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fae8-708f-af48-4d260ecc0ba6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	Tabungan BSI	savings	\N	\N	32000000.00	f	f	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fae9-7547-8bc6-f557d3858094	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	Kartu kredit BNI	credit	\N	\N	-1250000.00	f	f	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-faea-77f7-a15a-17210cb000ae	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	SPayLater	credit	\N	\N	0.00	f	f	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d151-0cda-701c-89ed-a4065be113d6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	Rekening pribadi Rina	bank	\N	\N	2400000.00	t	f	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d0f-76b4-a407-5676d675ea21	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	Dompet pribadi Bima	ewallet	\N	\N	900000.00	f	f	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d22-7683-b912-3fd11688befe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fa00-732f-9d7b-45c8d7795f1a	Uang saku	cash	\N	\N	50000.00	f	f	2027-01-01 19:54:39	2027-01-01 19:54:39
\.


--
-- Data for Name: asset_depreciations; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.asset_depreciations (id, household_id, created_by, asset_id, sequence, date, amount, book_value) FROM stdin;
01a2d150-fb13-7933-8430-a59621092600	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	1	2024-07-01	187500.00	21812500.00
01a2d150-fb14-7f1a-a3af-76c24d72d7d6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	2	2024-08-01	187500.00	21625000.00
01a2d150-fb16-72a7-9cf6-bd57607c8d1b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	3	2024-09-01	187500.00	21437500.00
01a2d150-fb17-75c2-8f5d-d8676acb4ac3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	4	2024-10-01	187500.00	21250000.00
01a2d150-fb18-7937-adcc-a70987eb7c9c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	5	2024-11-01	187500.00	21062500.00
01a2d150-fb19-7c93-bb5c-5c1f0e9dcf73	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	6	2024-12-01	187500.00	20875000.00
01a2d150-fb1a-7f2f-b491-a13ea87d704d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	7	2025-01-01	187500.00	20687500.00
01a2d150-fb1c-71b6-8a30-300e8d946f76	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	8	2025-02-01	187500.00	20500000.00
01a2d150-fb1d-732b-b5bc-41f24c83e467	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	9	2025-03-01	187500.00	20312500.00
01a2d150-fb1e-7608-a359-4783fb65b79f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	10	2025-04-01	187500.00	20125000.00
01a2d150-fb1f-7770-9e53-6fe1fb09ca0d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	11	2025-05-01	187500.00	19937500.00
01a2d150-fb20-7876-a97d-ac0b62b3f573	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	12	2025-06-01	187500.00	19750000.00
01a2d150-fb21-7a49-8d13-8da36534324b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	13	2025-07-01	187500.00	19562500.00
01a2d150-fb22-7cc4-91c5-d7bd7d287cbf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	14	2025-08-01	187500.00	19375000.00
01a2d150-fb23-7dfb-ad17-2c99d2f9362a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	15	2025-09-01	187500.00	19187500.00
01a2d150-fb24-7f26-8ee2-447934887a73	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	16	2025-10-01	187500.00	19000000.00
01a2d150-fb26-71be-8316-ee101b4f806d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	17	2025-11-01	187500.00	18812500.00
01a2d150-fb27-72c8-addc-9bc3d46b1946	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	18	2025-12-01	187500.00	18625000.00
01a2d150-fb28-7666-852c-de28c6c1e38b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	19	2026-01-01	187500.00	18437500.00
01a2d150-fb29-7b64-89de-d0c41722aeac	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	20	2026-02-01	187500.00	18250000.00
01a2d150-fb32-74bc-86a6-f3bb303a9a8b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	1	2025-07-01	604166.67	13895833.33
01a2d150-fb33-7a20-b437-8b667454cdf2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	2	2025-08-01	578993.06	13316840.27
01a2d150-fb35-711a-90e5-ed273ffa0d17	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	3	2025-09-01	554868.34	12761971.93
01a2d150-fb36-76a3-893b-a5b6f69ba4b5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	4	2025-10-01	531748.83	12230223.10
01a2d150-fb37-7be3-aac3-a222818cefb8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	5	2025-11-01	509592.63	11720630.47
01a2d150-fb39-704d-927d-bee5210fd3bb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	6	2025-12-01	488359.60	11232270.87
01a2d150-fb3a-728f-9563-590163a2da1e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	7	2026-01-01	468011.29	10764259.58
01a2d150-fb3b-756c-9c14-831c1d605c62	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	8	2026-02-01	448510.82	10315748.76
01a2d150-fb46-7676-8ac1-e941844d88b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	1	2023-09-01	56250.00	5343750.00
01a2d150-fb48-7049-b0f2-d41a2a54d6d0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	2	2023-10-01	56250.00	5287500.00
01a2d150-fb49-74f9-8ee0-8b65e83f6e2e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	3	2023-11-01	56250.00	5231250.00
01a2d150-fb4a-7b47-a6d0-b786863c4c76	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	4	2023-12-01	56250.00	5175000.00
01a2d150-fb4b-7ccc-8f19-7deb873a1e5d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	5	2024-01-01	56250.00	5118750.00
01a2d150-fb4c-7d43-a4ba-56e1b5565d35	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	6	2024-02-01	56250.00	5062500.00
01a2d150-fb4d-7f26-8d55-81f01a843803	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	7	2024-03-01	56250.00	5006250.00
01a2d150-fb4f-72cc-ab83-e8a9f391434c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	8	2024-04-01	56250.00	4950000.00
01a2d150-fb50-7558-977b-e46c7195587f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	9	2024-05-01	56250.00	4893750.00
01a2d150-fb51-778d-866e-8d4b9dbc51fa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	10	2024-06-01	56250.00	4837500.00
01a2d150-fb52-79ba-9148-4763ff80c5c6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	11	2024-07-01	56250.00	4781250.00
01a2d150-fb53-794b-a2c8-34d1abf85252	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	12	2024-08-01	56250.00	4725000.00
01a2d150-fb54-7824-ac13-58fe175aca56	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	13	2024-09-01	56250.00	4668750.00
01a2d150-fb55-77b6-ae36-5ebfadcd108a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	14	2024-10-01	56250.00	4612500.00
01a2d150-fb56-7722-9107-03422024e92d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	15	2024-11-01	56250.00	4556250.00
01a2d150-fb57-7618-96dd-2abc18e59675	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	16	2024-12-01	56250.00	4500000.00
01a2d150-fb58-78b4-8e91-ca8da0c22cda	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	17	2025-01-01	56250.00	4443750.00
01a2d150-fb5a-720c-9718-6fd75a8fa593	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	18	2025-02-01	56250.00	4387500.00
01a2d150-fb5b-75ba-8c3d-b92e687a98fc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	19	2025-03-01	56250.00	4331250.00
01a2d150-fb5c-7b5c-8b93-3e8e9e047330	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	20	2025-04-01	56250.00	4275000.00
01a2d150-fb5e-705e-8cfe-d45f307d7bbe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	21	2025-05-01	56250.00	4218750.00
01a2d150-fb5f-7143-a70e-55d319896639	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	22	2025-06-01	56250.00	4162500.00
01a2d150-fb60-722d-b145-deb3ee25a991	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	23	2025-07-01	56250.00	4106250.00
01a2d150-fb61-727a-8115-8d41e81adc0b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	24	2025-08-01	56250.00	4050000.00
01a2d150-fb62-750a-9a34-1b711b21f288	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	25	2025-09-01	56250.00	3993750.00
01a2d150-fb63-75f7-a63e-13b08d1507cd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	26	2025-10-01	56250.00	3937500.00
01a2d150-fb64-7818-b55d-7949b99f7557	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	27	2025-11-01	56250.00	3881250.00
01a2d150-fb65-7b95-99ef-f787f0338dda	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	28	2025-12-01	56250.00	3825000.00
01a2d150-fb66-7c14-b8fc-590ffd550a9b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	29	2026-01-01	56250.00	3768750.00
01a2d150-fb67-7ccc-9e85-46bb0cf952a5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	30	2026-02-01	56250.00	3712500.00
01a2d150-fe44-7ca3-8c13-56275516a808	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	21	2026-03-01	187500.00	18062500.00
01a2d150-fe4c-7d43-a052-60abff11ea11	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	9	2026-03-01	429822.87	9885925.89
01a2d150-fe55-7947-9b1c-193a9549c998	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	31	2026-03-01	56250.00	3656250.00
01a2d150-ffae-7a93-898f-8b9d65af320e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	22	2026-04-01	187500.00	17875000.00
01a2d150-ffb6-76a3-945e-636f2c85f08f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	10	2026-04-01	411913.58	9474012.31
01a2d150-ffbe-7ddf-8915-44bde42b8740	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	32	2026-04-01	56250.00	3600000.00
01a2d151-0122-7ad4-b1c0-6dd496445793	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	23	2026-05-01	187500.00	17687500.00
01a2d151-012a-7400-8988-96997fd2b321	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	11	2026-05-01	394750.51	9079261.80
01a2d151-0132-78f1-8f96-4bd7d5aa9a91	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	33	2026-05-01	56250.00	3543750.00
01a2d151-028f-7f3f-aece-9046bdf9211b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	24	2026-06-01	187500.00	17500000.00
01a2d151-0297-7d81-a341-98c2cff8a4fe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	12	2026-06-01	378302.58	8700959.22
01a2d151-02a0-7f5c-bb28-cde0788c054c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	34	2026-06-01	56250.00	3487500.00
01a2d151-040a-710e-945f-7128394aa9fa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	25	2026-07-01	187500.00	17312500.00
01a2d151-0411-7ff3-a201-6f51bbf998fd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	13	2026-07-01	362539.97	8338419.25
01a2d151-041a-7d53-809e-141ae2d1eed2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	35	2026-07-01	56250.00	3431250.00
01a2d151-0580-7bb6-bc5a-08a61c1212e9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	26	2026-08-01	187500.00	17125000.00
01a2d151-0589-7d74-9706-be1a363a67c2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	14	2026-08-01	347434.14	7990985.11
01a2d151-0593-730a-9a84-7b19e5bcbde6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	36	2026-08-01	56250.00	3375000.00
01a2d151-06fa-78f5-94dd-1f1e45cebb0b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	27	2026-09-01	187500.00	16937500.00
01a2d151-0701-7eed-91a3-b33a74fb39a7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	15	2026-09-01	332957.71	7658027.40
01a2d151-070a-7424-a4e3-afce991227c7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	37	2026-09-01	56250.00	3318750.00
01a2d151-0864-719d-aa6e-0c40a3440799	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	28	2026-10-01	187500.00	16750000.00
01a2d151-086c-71b6-93f1-47775c2ee4b0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	16	2026-10-01	319084.48	7338942.92
01a2d151-0874-7fb2-92d9-9caa3c49ef7c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	38	2026-10-01	56250.00	3262500.00
01a2d151-09df-7b74-8f35-7f5b4f2a9560	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	29	2026-11-01	187500.00	16562500.00
01a2d151-09e8-77ce-b325-337aa674b895	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	17	2026-11-01	305789.29	7033153.63
01a2d151-09f2-780c-b5f8-03ee1d3419f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	39	2026-11-01	56250.00	3206250.00
01a2d151-0b52-73d2-a4b4-1d2f612df426	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	30	2026-12-01	187500.00	16375000.00
01a2d151-0b59-7641-852e-bb34301225f9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	18	2026-12-01	293048.07	6740105.56
01a2d151-0b61-7a9f-a192-643b66d8a40c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	40	2026-12-01	56250.00	3150000.00
01a2d151-0c73-7f0e-9ba6-e3a6f78fb109	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb0e-71ae-8860-42bce199fdbc	31	2027-01-01	187500.00	16187500.00
01a2d151-0c7b-70ac-92c7-58bba1817d16	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb2d-7a18-b126-d9b1feda983b	19	2027-01-01	280837.73	6459267.83
01a2d151-0c83-7628-9e22-44f5ea8ba224	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb3f-72f1-9739-073c9a35cbf4	41	2027-01-01	56250.00	3093750.00
\.


--
-- Data for Name: asset_valuations; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.asset_valuations (id, household_id, created_by, asset_id, date, value, created_at, updated_at) FROM stdin;
01a2d150-fb02-7747-8af7-11682914587b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-faff-755c-90e0-17096dad3676	2026-02-01	720000000.00	2026-02-01 00:00:00	2026-02-01 00:00:00
\.


--
-- Data for Name: assets; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.assets (id, household_id, created_by, private_to, name, type, acquired_at, cost, salvage_value, method, useful_life_months, current_value, account_id, sold_at, sold_price, note, created_at, updated_at) FROM stdin;
01a2d150-faff-755c-90e0-17096dad3676	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	Rumah	property	2021-02-01	650000000.00	0.00	none	\N	720000000.00	\N	\N	\N	\N	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fb0e-71ae-8860-42bce199fdbc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	Sepeda motor	vehicle	2024-06-01	22000000.00	4000000.00	straight_line	96	16187500.00	\N	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 00:00:00
01a2d150-fb2d-7a18-b126-d9b1feda983b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	Laptop kerja	electronics	2025-06-01	14500000.00	1500000.00	declining_balance	48	6459267.83	\N	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 00:00:00
01a2d150-fb3f-72f1-9739-073c9a35cbf4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	Kulkas	equipment	2023-08-01	5400000.00	0.00	straight_line	96	3093750.00	\N	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: audit_logs; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.audit_logs (id, household_id, actor_id, private_to, action, target, created_at) FROM stdin;
01a2d150-f80a-7d7e-9161-fcca3e058c19	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	roles.insert	Pemilik	2027-01-01 19:54:34
01a2d150-f80e-7da1-b308-a7baee7e434a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	role_permissions.update	Pemilik	2027-01-01 19:54:34
01a2d150-f812-7d0c-9c90-304dda1a1d51	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	roles.insert	Pengelola	2027-01-01 19:54:34
01a2d150-f813-7720-bc24-5ff5e044b379	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	role_permissions.update	Pengelola	2027-01-01 19:54:34
01a2d150-f816-7297-973f-9f9274bfe3ad	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	roles.insert	Anggota	2027-01-01 19:54:34
01a2d150-f816-7a03-a4a6-f1e5d6d826e2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	role_permissions.update	Anggota	2027-01-01 19:54:34
01a2d150-f817-7f27-8416-82291446a226	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	roles.insert	Anak	2027-01-01 19:54:34
01a2d150-f818-7746-a0bd-55f18e94ab4a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	role_permissions.update	Anak	2027-01-01 19:54:34
01a2d150-f819-758c-b4da-73ae716bb665	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	roles.insert	Pengamat	2027-01-01 19:54:34
01a2d150-f819-7b72-9f31-e1063c9aae86	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	role_permissions.update	Pengamat	2027-01-01 19:54:34
01a2d150-f81b-7eb3-9e48-c40ca37bdcec	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	household_members.insert	Bima Contoh	2027-01-01 19:54:34
01a2d150-f862-76bc-a7d4-502e84cdb464	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	accounts.insert	Dompet tunai	2027-01-01 19:54:34
01a2d150-f938-76fd-a617-872553fcbb19	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	invitations.insert	istri@example.com	2027-01-01 19:54:35
01a2d150-f93b-7d84-bb6f-42f792d0adff	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	household_members.insert	Rina Contoh	2027-01-01 19:54:35
01a2d150-f93c-7356-bfff-a368e160cc41	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	invitations.update	istri@example.com	2027-01-01 19:54:35
01a2d150-fa09-7e77-9a34-e58ba66f06c1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	invitations.insert	anak@example.com	2027-01-01 19:54:35
01a2d150-fa0b-7e46-91ab-c4cab4805cb6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	\N	household_members.insert	Dito	2027-01-01 19:54:35
01a2d150-fa0c-733f-82da-967db177522e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	\N	invitations.update	anak@example.com	2027-01-01 19:54:35
01a2d150-fad7-7ddb-8d40-e52ba99c9a40	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	invitations.insert	kakek@example.com	2027-01-01 19:54:35
01a2d150-fad9-7c87-b719-43c4c1f62dec	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-facf-794f-a702-0b4af6bf1c54	\N	household_members.insert	Kakek Contoh	2027-01-01 19:54:35
01a2d150-fada-72de-8b98-44ce8c73107d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-facf-794f-a702-0b4af6bf1c54	\N	invitations.update	kakek@example.com	2027-01-01 19:54:35
01a2d150-fae3-7e7a-a175-953bf12ff41b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	accounts.update	Dompet tunai	2027-01-01 19:54:35
01a2d150-fae5-7698-a3cc-30c899ee4689	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	accounts.insert	BCA utama	2027-01-01 19:54:35
01a2d150-fae6-78b0-bf78-411842091514	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	accounts.insert	Mandiri belanja	2027-01-01 19:54:35
01a2d150-fae7-78c4-9d9b-9706286f8cf3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	accounts.insert	GoPay	2027-01-01 19:54:35
01a2d150-fae8-7e0c-86dd-fbd7003112a5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	accounts.insert	Tabungan BSI	2027-01-01 19:54:35
01a2d150-faea-720d-976b-0f79cdba812b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	accounts.insert	Kartu kredit BNI	2027-01-01 19:54:35
01a2d150-faeb-733a-94c5-a157de996d09	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	accounts.insert	SPayLater	2027-01-01 19:54:35
01a2d150-faee-72d1-b8ed-9ed4186a24f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	ledger_accounts.insert	Uang jaminan sewa	2027-01-01 19:54:35
01a2d150-faf8-7352-965f-ae799ca0c27b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	recurring_transactions.insert	Gaji bulanan	2027-01-01 19:54:35
01a2d150-faf9-7ca1-8680-0e6ff0d047e5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	recurring_transactions.insert	Listrik	2027-01-01 19:54:35
01a2d150-fafb-7332-b2ee-dbf7d489c6b0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	recurring_transactions.insert	Internet rumah	2027-01-01 19:54:35
01a2d150-fafd-7080-8866-5b6144248e4a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	recurring_transactions.insert	Uang sekolah anak 1	2027-01-01 19:54:35
01a2d150-fafe-77fd-9885-c48ed418e122	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	recurring_transactions.insert	Daycare anak 2	2027-01-01 19:54:35
01a2d150-fb01-78eb-8137-94d3a49902f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	assets.insert	Rumah	2027-01-01 19:54:35
01a2d150-fb0e-7e95-96a8-4ce0f603109d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	assets.insert	Sepeda motor	2027-01-01 19:54:35
01a2d150-fb2e-78d9-968b-cf93ef7a85bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	assets.insert	Laptop kerja	2027-01-01 19:54:35
01a2d150-fb40-7196-87be-aa64f616c339	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	assets.insert	Kulkas	2027-01-01 19:54:35
01a2d150-fb6f-716e-98e4-489f615ff879	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	debts.insert	KPR rumah	2027-01-01 19:54:35
01a2d150-fb70-7f02-801a-ec3ab91878ab	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	debts.insert	Cicilan laptop	2027-01-01 19:54:35
01a2d150-fb72-7980-a56d-010d702cec3a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	debts.insert	Pinjaman saudara	2027-01-01 19:54:35
01a2d150-fb75-7e9c-81e6-cb6773c5db18	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	investments.insert	Reksa dana indeks	2027-01-01 19:54:35
01a2d150-fb77-794f-8f69-c4b25e3bb6aa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	investments.insert	Emas Galeri 24 10 gram	2027-01-01 19:54:35
01a2d150-fb79-70a9-8d26-ef50359c2b44	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	investments.insert	Emas Antam 2 gram	2027-01-01 19:54:35
01a2d150-fb7a-782a-9158-87b513e18f85	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	investments.insert	Tabungan Emas (Tring)	2027-01-01 19:54:35
01a2d150-fb7b-7c5b-8c15-978c308830ff	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	investments.insert	PT Contoh Tbk	2027-01-01 19:54:35
01a2d150-fb7d-7222-8160-3987e0745bf2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	investments.insert	Deposito 12 bulan	2027-01-01 19:54:35
01a2d150-fb9d-7832-983b-912545535a44	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	goals.insert	Dana darurat	2027-01-01 19:54:35
01a2d150-fb9f-71c9-ae13-2ad12d663e29	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	goals.insert	Liburan keluarga	2027-01-01 19:54:35
01a2d150-fba6-768c-93ec-401fb555c5ca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:35
01a2d150-fbae-7b65-a3e3-07af28d429e3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:35
01a2d150-fbb5-7585-8364-753f57b6c08b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:35
01a2d150-fbb9-7065-bfc2-dc297b114e9a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:35
01a2d150-fbbc-7855-bc20-46c8bab95417	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:35
01a2d150-fbc1-7c21-8cf5-3b551574c1fe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:35
01a2d150-fbc6-7d69-8f75-3f101b49563e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:35
01a2d150-fbcb-7b7b-b74b-ce0465c9cc0a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:35
01a2d150-fbd0-7932-a7f1-421597eae67c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:35
01a2d150-fbd5-768b-8d66-457a6e402698	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:35
01a2d150-fbda-7702-a08f-3fada568c0c6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:35
01a2d150-fbdf-74b4-b2f4-b0bf22a09924	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:35
01a2d150-fbe4-78ec-b33e-835d44a8d223	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:35
01a2d150-fbe9-777b-b44e-3a566bc08fc3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:35
01a2d150-fbec-7384-9679-8a63e9708f13	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:35
01a2d150-fbef-726c-a2c0-05e435fe5807	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:35
01a2d150-fbf2-70c1-9fac-0c12b77ea5f6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:35
01a2d150-fbf4-7e1a-aaad-86b265194762	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:35
01a2d150-fbf7-7a68-ab36-781039eaad5b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:35
01a2d150-fbfa-77fe-8bdd-deb12f880a8c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:35
01a2d150-fbfd-74db-bb85-a751336a99d4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:35
01a2d150-fc00-770a-b6d7-87e87413497c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:35
01a2d150-fc04-7124-b0d5-42c96bf19ddd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:35
01a2d150-fc07-72b2-b470-3f81932a7f26	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:35
01a2d150-fc09-7b79-8574-8a7aee101b50	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:35
01a2d150-fc0c-7350-a9c1-ec72fd36b65a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:35
01a2d150-fc0e-7b4e-9720-9858b7e746a0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:35
01a2d150-fc11-76fa-8a39-4de983c99455	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:35
01a2d150-fc14-7583-b0f7-973c51875fbd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:35
01a2d150-fc17-724d-abfa-c6b644aa4523	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:35
01a2d150-fc19-7c25-9a05-1858374d9b38	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:35
01a2d150-fc1f-70f3-955a-e03300d8a589	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:35
01a2d150-fc24-7dba-9830-39a1b9a5e90e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:35
01a2d150-fc2a-74c2-8fcb-91cc26b2870f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:35
01a2d150-fc2f-7906-8b89-1383ac2e21fe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:35
01a2d150-fc35-7235-8e5e-74bf2d15ee59	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:35
01a2d150-fc3b-7ca0-aa46-1040c4a14307	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:35
01a2d150-fc42-73a5-b924-a57990777bd7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:35
01a2d150-fc48-7cbf-9e84-d2520c0e2a36	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:35
01a2d150-fc4e-79a2-a6c2-287be8c4513d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Buku	2027-01-01 19:54:35
01a2d150-fc55-77b0-bed9-3ebb439ab084	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:35
01a2d150-fc5d-72a2-a78d-eff750105ca3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bioskop	2027-01-01 19:54:35
01a2d150-fc61-76d3-994c-77cd67187c06	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:35
01a2d150-fc65-7685-a4c8-e8039395b47c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:35
01a2d150-fc68-77b7-82f8-016ec99dda69	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:35
01a2d150-fca8-7938-b291-f34562c2ee0c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fcaa-7457-b6d0-ae66c5e1510c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fcab-7a17-9fb6-7ca2b2cc746c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fcad-71d0-a586-2cb3ca49f271	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fcae-76ae-a0a2-75df0757c0bb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fcaf-7d06-8ec4-91011de01404	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fcb0-7f1b-8852-48b9c6846753	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fcb2-7519-892d-d6e463fd4c43	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fcb3-74bb-91e5-fbbc16ce0c1a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:35
01a2d150-fd04-7983-b22c-e6d65f1d0145	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:36
01a2d150-fd0b-77f9-93ee-902605833696	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:36
01a2d150-fd12-7020-8a66-4be6b36c686b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:36
01a2d150-fd15-79b1-b045-2530a9e423ea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:36
01a2d150-fd19-7628-97c4-e261583d7fe2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:36
01a2d150-fd1e-7ed6-9e54-d51aaa3c00fa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:36
01a2d150-fd24-737d-8306-36673a2d82f7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:36
01a2d150-fd29-7894-8ea6-9f14d60d1c7a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:36
01a2d150-fd2e-7e8d-a7c5-7dad6ac49c89	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:36
01a2d150-fd34-7245-ba2f-77bdd7f60c50	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:36
01a2d150-fd39-7707-bfd2-bf6c116e9dcd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:36
01a2d150-fd3e-7984-a79d-34f326df8809	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:36
01a2d150-fd43-7ddd-9e1f-937255afb8ad	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:36
01a2d150-fd48-7bc9-bcbb-ea4eae9380b9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d150-fd4b-772c-a88f-45e516e11b65	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d150-fd4e-733a-b112-c1d98cbf1e9e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:36
01a2d150-fd51-7265-8448-f3f85314f10f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d150-fd53-7e18-828b-2277534a6fbf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d150-fd56-7a7a-b74a-881920a4c9b4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:36
01a2d150-fd59-7601-978d-85ee020168d6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:36
01a2d150-fd60-791c-9364-b4e330e053ef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:36
01a2d150-fd63-75f0-bde5-f7277626d520	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:36
01a2d150-fd66-71fb-81cd-357e5427feec	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:36
01a2d150-fd68-7cad-a7d9-4d3b80363dae	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:36
01a2d150-fd6b-7969-8ec8-563cb23228d3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d150-fd6e-75c9-bd66-8c71c7228376	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d150-fd71-712b-9d4a-c16109672889	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d150-fd73-7d1d-bb3c-6ca9e5fdfdc5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d150-fd76-79ac-a672-e0baf2bc122c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:36
01a2d150-fd79-7511-b2be-25159823714e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:36
01a2d150-fd7c-7198-9dbd-061d0cfadf56	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:36
01a2d150-fd81-7409-bf8b-ca6b1a6a4726	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:36
01a2d150-fd86-77b5-8fd6-df9d0f97c698	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:36
01a2d150-fd8b-79ea-ad00-108bbc661baf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:36
01a2d150-fd90-7dcd-a634-3cec3c3787bd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:36
01a2d150-fd96-70c1-9049-e8114643da0a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:36
01a2d150-fd9b-75f2-b300-3b065a682894	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:36
01a2d150-fda0-7718-b23b-eeddfaf1b4ec	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:36
01a2d150-fda5-7726-ba36-84f9453113ff	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:36
01a2d150-fda9-7a89-8d33-b734a330dcf3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Buku	2027-01-01 19:54:36
01a2d150-fdae-734a-9e8d-1e65a96a70ba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:36
01a2d150-fdb2-7a56-87ff-a3d5dec6d6b9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tiket wisata	2027-01-01 19:54:36
01a2d150-fdb5-72b1-9afd-ee082a31ab78	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:36
01a2d150-fdb7-7a50-9b3c-b54e2832eb92	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:36
01a2d150-fdba-7947-a495-3583142a5c2b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:36
01a2d150-fe05-72cc-baba-b6c2e47eee87	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe06-7593-a2b9-6bfd216c0dea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe07-771e-9498-a2913527e195	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe08-780d-a166-fa11ada2d5ba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe09-798f-8d77-c4895a652825	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe0a-7ae6-863a-4bfe6de9956b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe0b-7b53-820e-a831ea24ce1f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe0c-7c87-b806-4befbfe59d2b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe0d-7eb4-93f0-756cee787674	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-fe68-7bb3-bd30-e2593b070c97	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:36
01a2d150-fe6f-7c12-a004-36e2fc57de39	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:36
01a2d150-fe76-7185-be3b-a2f294c1fa96	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:36
01a2d150-fe79-7f2d-9a91-07397dab3bb8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:36
01a2d150-fe7d-7bf6-8f95-98ed8842e2b1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:36
01a2d150-fe83-71c6-9819-cc5f1b4e719c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:36
01a2d150-fe88-79d9-aab6-5de1dbe23a3a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:36
01a2d150-fe8e-73da-8347-e5b54c2ff35f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:36
01a2d150-fe93-7892-a23f-c007aaf53df7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:36
01a2d150-fe98-7ce2-bcaa-e95865838898	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:36
01a2d150-fe9e-728c-930b-e287b6f099a4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:36
01a2d150-fea3-7595-91e7-5dfc5e202d3b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:36
01a2d150-fea8-79bd-b1dd-b1531548144a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:36
01a2d150-fead-7899-99d4-d216ba98c600	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:36
01a2d150-feb0-7677-86d4-bca1700c47b1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d150-feb3-7332-a10b-67578f25955b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d150-feb6-7008-b201-3b3e93c0add4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d150-feb8-7b34-b950-3004758259f2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d150-febb-7849-9ce2-80ce17ad7fb3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:36
01a2d150-febe-76c3-ac3d-d51284b33192	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:36
01a2d150-fec1-77d6-bd4a-93c6ee06d291	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:36
01a2d150-fec4-7e6d-b158-903057d9be50	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:36
01a2d150-fec8-71a8-9799-24366ede7e22	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:36
01a2d150-fecb-7201-9678-6f3db5956b2f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:36
01a2d150-fece-765d-b94c-313fa3bf76f8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d150-fed1-776b-9a89-a50d29971ee0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d150-fed4-7566-ac6a-9764e750aef9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d150-fed7-7233-ab3b-f84ed1a65857	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d150-fed9-7f3d-a6d4-e7afb2e1da73	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:36
01a2d150-fedc-7d21-88c2-21cda76b426f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:36
01a2d150-fedf-7d37-96d7-6e78ea44f939	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:36
01a2d150-fee5-7563-9ebb-1a4bc09612b6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:36
01a2d150-feea-7a2d-b397-a54425699398	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:36
01a2d150-fef0-786f-ac49-317a6f91deed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:36
01a2d150-fef6-7c11-8951-1886b927b2f1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:36
01a2d150-fefc-748c-a358-43b02545b6b6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:36
01a2d150-ff01-7b31-a991-b0bfa28036d5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:36
01a2d150-ff07-7157-97eb-47103c8073e8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:36
01a2d150-ff0c-73a2-b4c7-2b3a9519de12	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:36
01a2d150-ff11-7167-a8fb-fea7529af3e2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Buku	2027-01-01 19:54:36
01a2d150-ff16-74d8-ae95-7f1811ad7cca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:36
01a2d150-ff1b-7721-be2c-17b4f0219d57	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bioskop	2027-01-01 19:54:36
01a2d150-ff1e-77a5-88bc-4287499e501e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:36
01a2d150-ff21-735c-99c3-f7c513ad3051	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:36
01a2d150-ff23-7f12-9092-0a7cc1f0b516	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:36
01a2d150-ff27-7908-9ee9-70fd1171862d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Proyek sampingan	2027-01-01 19:54:36
01a2d150-ff72-7a98-84a5-16f174738697	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ff73-7bfd-a1f4-13d7ebe21598	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ff74-7ce0-8bd9-9d14f085819e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ff75-7efb-8767-c7e19937ba6c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ff77-7017-b2c5-ee231cdfeb10	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ff78-70e7-8f49-730d7ac1286b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ff79-715d-b1ed-69613dd3967b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ff7a-73ae-b7f2-4f1b64a0a407	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ff7b-7400-beaf-e964326f3b78	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:36
01a2d150-ffcf-7bb6-97e7-94c7fd6d3100	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:36
01a2d150-ffd6-748b-b62d-067debee5e37	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:36
01a2d150-ffdc-77c4-b006-03c2ac24c113	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:36
01a2d150-ffe0-7755-b35f-647c2a1320bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:36
01a2d150-ffe4-70c4-b974-fe18b370b13a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:36
01a2d150-ffea-7b8e-bddc-b380de28637c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:36
01a2d150-fff1-7435-ab91-31a6d7f31496	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:36
01a2d150-fff6-7226-9c7a-6452159a7226	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:36
01a2d150-fffb-7eec-9209-ad184c4fcaed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:36
01a2d151-0001-7343-8834-c8c47bfc8c41	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:36
01a2d151-0006-772f-a959-c144c3a91741	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:36
01a2d151-000b-7d45-9ab8-1d685e757d9f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:36
01a2d151-0010-7f5c-b7c6-c51bbdf2b701	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:36
01a2d151-0015-7904-97fc-9f0663cc42f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d151-0018-7af3-a391-efc397463257	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:36
01a2d151-001b-7b26-ba35-47801451e617	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:36
01a2d151-001e-7bc4-8f84-57cd595c74d0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:36
01a2d151-0021-78c8-b625-34e4252d38ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:36
01a2d151-0024-7665-bd25-bf4ea764142f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:36
01a2d151-0027-7705-9241-663c9790f797	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:36
01a2d151-002a-783d-a6cc-eae71bc32dc5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:36
01a2d151-002d-7a2c-a5b0-8f389cb323d5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:36
01a2d151-0031-72e0-b4b1-74230ec385d1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:36
01a2d151-0034-7df5-9b7f-3acd84cacac2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:36
01a2d151-0037-7e79-b7ea-1a368efa02d6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d151-003b-77a0-b90b-b22aea6492f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d151-003e-79b7-81fc-3a7ffefcae35	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d151-0041-789a-b160-f065e2720d06	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:36
01a2d151-0044-7f59-a036-38afa8763dea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:36
01a2d151-0047-7e1c-a6f5-33f808957508	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:36
01a2d151-004a-7df2-9318-532624b30171	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:36
01a2d151-0050-7778-92f8-aea85e26dfab	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:36
01a2d151-0056-75c2-a47a-7f0c518526e8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:36
01a2d151-005b-7c03-8939-e246e7a3edd4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:36
01a2d151-0062-76dd-affb-0d6f62e827a6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:36
01a2d151-0068-7131-a726-46ba1d26cba2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:36
01a2d151-006c-7e19-b13c-8153f71f21b4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:36
01a2d151-0073-75cc-be41-5f9479af33b5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:36
01a2d151-0079-70fe-8dd7-619e41f0291e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:36
01a2d151-007e-76d7-8dd0-6f3ea25091c1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Buku	2027-01-01 19:54:36
01a2d151-0083-77dd-af69-953974536430	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:36
01a2d151-0087-7ec0-9350-82c2969f1c6d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bioskop	2027-01-01 19:54:36
01a2d151-008a-7ab8-830f-37fa57c45661	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:36
01a2d151-008d-75a7-b546-f389fd7bb8f6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:36
01a2d151-0090-7409-9423-c807db37d7dd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:36
01a2d151-00e2-76b1-a12c-ac0d2d7d0dc3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-00e3-794f-aee2-a95a684453a4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-00e4-7bd0-bcd0-8edfc0f5097c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-00e5-7e2e-8a73-cfef37459f39	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-00e6-7ef1-8019-a73250831235	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-00e8-70c6-b719-ae509331c321	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-00e9-71bb-8e72-5aabbaa47232	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-00ea-746f-bf6e-b75266b941b3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-00eb-7746-9bb3-025422cc063e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-0144-7d55-81fc-64c2e6ccebef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:37
01a2d151-014b-7ca7-a234-6f9a4bc02269	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:37
01a2d151-0152-790f-ac53-2857e1ca5673	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:37
01a2d151-0156-7b93-89e5-2795939988f3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:37
01a2d151-015a-7d9d-8959-538fcac46410	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:37
01a2d151-0160-7b9f-b516-abc2555704f9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:37
01a2d151-0166-7e06-bd60-2f3019600c08	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:37
01a2d151-016c-7eb7-b008-39e2e2be4db0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:37
01a2d151-0173-711f-9c7c-a16a9e13d354	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:37
01a2d151-0179-7331-b754-24ca80137d8e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-017f-74af-a85d-e78251dd322e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-0185-75ec-af11-6eed11597670	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:37
01a2d151-018b-7709-b4fa-e5b87fc8990c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:37
01a2d151-0191-7e13-9b6b-b761e051251e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-0194-7e97-a95a-b710a1379ab2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:37
01a2d151-0198-71d2-adb3-f475ca02a2b5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-019b-7237-968f-befbd6be6b9d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-019e-7287-a271-ada322530705	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-01a1-7224-b548-b99eddcbb7d2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:37
01a2d151-01a4-7224-aaa8-aa867f42a620	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:37
01a2d151-01a7-7354-8f7a-c86c55466a85	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:37
01a2d151-01aa-7056-97f3-867d797f3030	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:37
01a2d151-01ac-7d10-9716-4d8dfcb41cec	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:37
01a2d151-01af-795c-88fa-7de5996d4f1f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:37
01a2d151-01b2-77ed-bd03-691d12bf5278	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-01b5-7524-a3f3-b34c090becb2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-01b8-728b-a760-c2b212ca305f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-01ba-7df4-a9e5-35e0be364170	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-01bd-7898-bc6f-76741d59e843	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:37
01a2d151-01c0-75e4-8511-b2eaffc7629f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:37
01a2d151-01c3-7233-97bc-f484a9c732d8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:37
01a2d151-01c8-7377-a103-c920c03e3b5a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-01cd-7af3-9b03-82dac0422139	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-01d4-727c-b168-0846464bb83e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-01da-7412-9a41-fd802b63da86	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-01e0-70f0-ad99-62b1778324ee	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:37
01a2d151-01e5-7c6c-94ad-863935690279	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:37
01a2d151-01eb-777c-80da-ea0eccc2a0f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:37
01a2d151-01f0-7d4d-95d1-eaeb05eea1ef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:37
01a2d151-01f5-7850-b941-d38b0bcf53a1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Buku	2027-01-01 19:54:37
01a2d151-01fa-72be-8be0-ccfb3669af75	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:37
01a2d151-01fe-7e89-a8ab-882bdb938d5c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tiket wisata	2027-01-01 19:54:37
01a2d151-0201-7be6-b762-38e26c643e0a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:37
01a2d151-0204-7669-b34b-46d37bced696	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:37
01a2d151-0207-776c-bfdd-74af78981352	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:37
01a2d151-0250-721f-82be-f53a2048428b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-0251-7776-bf0a-11d1b7fc7b7e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-0252-7cc1-b643-38d2df5a2798	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-0254-717b-b7ff-fddd50855a82	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-0255-75a2-8d83-6863342a71d8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-0256-7752-ad1f-0550f27e85ba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-0257-79d4-8803-144894120d92	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-0259-703d-9a79-8e2cbc70d242	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-025a-75a1-97fd-885b6089fb86	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-02b5-7451-9f97-a3592bcce27c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:37
01a2d151-02bc-776a-a06e-d22b2b85a3f5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:37
01a2d151-02c3-73a2-9f3e-c40a696e9703	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:37
01a2d151-02c7-7aa8-ad6f-4b5dff31e0df	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:37
01a2d151-02cb-7dff-96ee-a3413bf59d51	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:37
01a2d151-02d2-71d6-a0af-460c4699161f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-02d8-742c-9649-cbf4cffa8fad	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:37
01a2d151-02de-77f0-b353-edf22cc1432d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:37
01a2d151-02e4-7d38-91c8-3b92fbbd5bd0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-02ea-7212-b6c1-2da5da62a588	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-02ef-746b-b13b-5319dfa27702	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-02f4-736e-a53d-b588b9d1187a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:37
01a2d151-02f8-7e3c-bf66-d28d08eeeed3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:37
01a2d151-02fe-736e-ac32-358c59981549	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-0301-7849-825a-57e90fa22ad6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-0304-78f7-b2ce-0ded499f3171	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:37
01a2d151-0308-75e5-9043-c46244d13b3a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-030b-7a59-b92a-b12f61184bd8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-030f-731a-a413-8e6759e8af63	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:37
01a2d151-0312-770d-8348-e901e5e27d70	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:37
01a2d151-0315-78f6-8359-11fe33c3b05c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:37
01a2d151-0318-7bea-8050-d4ff6eea7e5c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:37
01a2d151-031c-7095-809e-7220b1dfd776	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:37
01a2d151-031f-75a6-ac46-ac92829c28f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:37
01a2d151-0322-787d-b579-28878750711c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-0325-7a62-8954-d495453c9835	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-0329-7115-94a2-e84cbfd421f2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-032b-7ed0-a6fe-47f02a58e9bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-032e-7cb9-81a3-c820ed968b59	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:37
01a2d151-0331-7b99-8d0f-c252f2876c6f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:37
01a2d151-0334-77d3-8900-5fe38e9c2ee3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:37
01a2d151-033a-7687-a15c-04b5c133121f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-0340-73f4-a862-16fc5aaaccfb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-0345-7a76-89cc-6cf9e268b334	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-034b-7806-a08f-f4e97ab8f916	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-0350-792b-a18e-36fc1e7e0b6a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:37
01a2d151-0355-7dde-aca6-429cca98bfde	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:37
01a2d151-035b-74e3-8ceb-85b1fef4ee75	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:37
01a2d151-0360-7ccb-810a-4fcb7f1d3c65	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:37
01a2d151-0365-7c47-951c-a473da95d358	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Futsal	2027-01-01 19:54:37
01a2d151-036a-7b75-bd89-9b26e88751b4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:37
01a2d151-036f-7ef6-a7cf-59f76d82541f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tiket wisata	2027-01-01 19:54:37
01a2d151-0372-7af2-9a60-9367605734e1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:37
01a2d151-0375-7b6b-b7ec-15f5536fba25	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:37
01a2d151-0378-7729-bcc7-daa499e670a7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:37
01a2d151-03c9-7ba2-8801-060e4a4c5d9a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-03ca-7e00-8d6b-a408b94e9b61	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-03cb-7f37-b7d5-33085302c94c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-03cd-73cf-a1d7-aaa08297042c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-03ce-7664-8b9b-d8357c9ff436	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-03cf-781d-b51d-09b07c401c5b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-03d0-7a32-8f2d-3b2b2ac416ec	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-03d1-7bda-b121-9fc297d664f5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-03d2-7ec9-8406-fd21a5f894bb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:37
01a2d151-042d-74c4-8ac1-d2fcf8312109	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:37
01a2d151-0434-716b-b39d-55d22b733eda	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:37
01a2d151-043a-7aae-8796-5af813cc8bee	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:37
01a2d151-043e-7bda-a390-11af168bd57b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:37
01a2d151-0442-7bd2-aa40-6de2383f8c13	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:37
01a2d151-0447-7e7a-bdf4-730792515f48	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-044d-767a-b7b5-d10ab14b9c3e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:37
01a2d151-0452-73e4-a06f-d68650fd2fab	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-0457-7971-a159-8aef9f1c589b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:37
01a2d151-045d-7e34-91de-4fbf5de5f6fc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:37
01a2d151-0463-7e78-a1f4-d33eb69de766	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:37
01a2d151-046a-7484-9727-044211a2a4e7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:37
01a2d151-0470-70ad-b412-2d3076d16298	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:37
01a2d151-0475-7809-bc4c-9127a944f9a9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-0479-709a-ba37-7834f56a2316	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:37
01a2d151-047c-77fa-bda4-77209aa966e5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:37
01a2d151-047f-7bd8-b10e-68807a895e5e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:37
01a2d151-0482-7a9b-b3b5-e17e78c7f5ae	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:37
01a2d151-0485-776d-ac4c-2fedad408cd4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:37
01a2d151-0488-743b-8bfd-13430c1ff8d1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:37
01a2d151-048b-75b8-b74e-748ef4fab5ea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:37
01a2d151-048e-7a48-8888-3e577b17f890	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:37
01a2d151-0491-7ea0-ba72-281b1d2d95b1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:37
01a2d151-0494-78d0-9512-6a780f4905ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:37
01a2d151-0497-7bf3-bb3e-baf873c933e9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-049b-78ad-923d-a980be1e9d4d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-049e-7a8f-955f-6140ff2b94d4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-04a2-75e1-ae83-0a4c9bc83613	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:37
01a2d151-04a5-7661-b990-fc9706fef6db	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:37
01a2d151-04a8-780b-9103-1d6807b4b54b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:37
01a2d151-04ab-76bf-aab7-7d32b8ff5f38	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:37
01a2d151-04b0-7f51-b238-dea312fd4916	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-04b6-79ad-9225-d5784e64a0c8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-04bb-7f21-8ec1-415e8ba92784	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:37
01a2d151-04c1-72ab-a499-64388775833f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:38
01a2d151-04c6-7ba9-bcf7-a78745e214c5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:38
01a2d151-04cb-79bb-99ee-f1e3fd8a90af	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:38
01a2d151-04d0-7f01-af82-eb23cd6fb039	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:38
01a2d151-04d5-7eca-b063-a5b57013a8f5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:38
01a2d151-04da-7586-93e5-25c86a663a82	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Futsal	2027-01-01 19:54:38
01a2d151-04df-723d-a40c-41bf3fc2370a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:38
01a2d151-04e5-70bd-ac71-12c66cd78616	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tiket wisata	2027-01-01 19:54:38
01a2d151-04e8-7532-83f8-4a9e796b4453	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:38
01a2d151-04eb-7afb-a649-922ae928ae5d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:38
01a2d151-04ee-7cdf-8f5e-82eb937b4638	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:38
01a2d151-04f2-7d00-b202-5dcdca76b3fe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Proyek sampingan	2027-01-01 19:54:38
01a2d151-0544-7441-b4d9-a2502d2e77d1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0545-7684-a4f7-5826ada02050	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0546-7687-a68e-c75faa5c7978	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0547-753b-8c01-26d45720673e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0548-7461-aa83-eeb482015ee4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0549-7331-9038-0374279cbf10	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-054a-735d-a8c8-8b8e46bac0d4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-054b-739c-b36b-4d70f6d8defa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-054c-72a4-9421-f612dc99427d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-05a4-7372-9199-ab949c5c7e6e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:38
01a2d151-05aa-7bf6-a592-10db50908eef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:38
01a2d151-05b0-7d38-90c1-b6b5b809bdef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:38
01a2d151-05b4-78d7-81a5-3e82fb7e54a2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:38
01a2d151-05b8-7406-b160-cc6ebf6f42f2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:38
01a2d151-05bd-78c0-bf0d-39ddfe8c2199	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:38
01a2d151-05c2-7ce1-83c3-2718d530730c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:38
01a2d151-05c8-7427-a2a3-10b4c39556c8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:38
01a2d151-05cd-7874-a5b1-1356ac6fcf4b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:38
01a2d151-05d2-7ebd-b79c-f5233f8cc29f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:38
01a2d151-05d8-72d6-8b53-f3934dbc43ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:38
01a2d151-05dd-74a8-a028-403440ea1ca7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:38
01a2d151-05e3-7139-bea7-751c2d644d39	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:38
01a2d151-05e8-7aaf-a0f6-3f4972f54431	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:38
01a2d151-05eb-7749-87fd-4886b9e1c728	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:38
01a2d151-05ee-752f-8a23-8d10501ebde5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:38
01a2d151-05f1-7444-b0ad-9be672836931	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:38
01a2d151-05f4-7bb6-854e-8a7be8441e16	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:38
01a2d151-05f7-7b0a-9ac3-70ef7eecb6a3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:38
01a2d151-05fa-7b41-a2b0-e25ccbf9898b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:38
01a2d151-05fd-7a13-bccf-7032ada02288	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:38
01a2d151-0600-7e73-8d62-4dc1357db3e9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:38
01a2d151-0603-7bf5-953e-b900c4592c01	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:38
01a2d151-0606-7cfb-8823-8e469604c657	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:38
01a2d151-060a-7227-b6c6-7c3ef6ccb310	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:38
01a2d151-060d-74a0-aafd-75d518ca11c0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:38
01a2d151-0610-75ba-b711-bcc18040576c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:38
01a2d151-0613-76ab-a485-9438b7566dea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:38
01a2d151-0616-73e3-b43d-8ce5bbfbf7d2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:38
01a2d151-0619-7101-a801-2a499c6175b7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:38
01a2d151-061c-72e8-abae-d1be9f68892c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:38
01a2d151-0621-7946-87cc-e41eeea32417	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:38
01a2d151-0627-7f05-a2f3-0c3323223d7f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:38
01a2d151-062d-7a40-8f71-82ffbc10bcb2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:38
01a2d151-0633-799e-8332-82aed414a048	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:38
01a2d151-0638-796b-9385-dca2d5937ebe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:38
01a2d151-063d-776e-be11-9395c9b21e5e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:38
01a2d151-0643-75aa-ae50-33a08568ac2d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:38
01a2d151-0648-795a-a784-25eca56800dc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:38
01a2d151-064d-773f-9afe-fd12334ff75d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Futsal	2027-01-01 19:54:38
01a2d151-0652-75af-b604-3efb5ed1dac3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:38
01a2d151-0657-752b-9322-5eb0ba2f5ab3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tiket wisata	2027-01-01 19:54:38
01a2d151-065a-762e-b00e-2fd345f81edb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:38
01a2d151-065e-718d-ba7e-12c62f36209b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:38
01a2d151-0661-727a-8519-efb1490975fa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:38
01a2d151-067d-788a-bbae-359c07deeec2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sepatu sekolah	2027-01-01 19:54:38
01a2d151-06b6-7a14-a40f-a0b67974d71d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-06b7-7eeb-961d-e91f5dce5934	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-06b9-735c-85f4-3414b58a945c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-06ba-79d1-9e58-b1289dc1c174	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-06bb-7e3c-b6dd-d3566c8c1abf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-06bd-7403-ae63-ec5f23ef580a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-06bf-716c-a092-7379019e9b5a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-06c0-79ea-a4d7-27b2cd9a00e7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-06c2-73ac-a29c-29055ecef758	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-071b-73af-8741-cb0c29e90c1e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:38
01a2d151-0721-76a1-be11-623569a39d74	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:38
01a2d151-0727-7686-9181-5ec022694acd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:38
01a2d151-072b-70f5-80c0-deb19eb3fa63	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:38
01a2d151-072e-79f3-bb40-545048a3f4b3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:38
01a2d151-0733-7c06-b356-4b969fb2cf21	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:38
01a2d151-0739-7530-829e-0db82ed98628	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:38
01a2d151-073e-79a1-aebc-ce9f596ffc23	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:38
01a2d151-0743-7d70-b49a-8ef221b1006d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:38
01a2d151-0748-7f11-83ae-432509d8a21e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:38
01a2d151-074e-72ff-9b09-45a67c85647b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:38
01a2d151-0753-76c7-a767-2be741e80956	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:38
01a2d151-0759-727b-91d1-59936929ec6a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:38
01a2d151-075e-71e3-a40f-bd743d5efdbb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:38
01a2d151-0760-7cc5-9026-f3a636bdcbbd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:38
01a2d151-0763-79eb-8ead-f26003054e31	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:38
01a2d151-0766-7762-95cb-9d9318b8b093	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:38
01a2d151-0769-7285-a70b-73519cbe4239	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:38
01a2d151-076b-7e42-bf5e-3afc842650bd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:38
01a2d151-076e-7b24-a675-6d5c432806e0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:38
01a2d151-0771-768e-ad3d-2c3f0865e545	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:38
01a2d151-0774-731b-9c60-3f8a269e6870	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:38
01a2d151-0777-7027-8e7f-a45c51c0c95f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:38
01a2d151-0779-7ac3-9235-c838315de7ce	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:38
01a2d151-077c-762a-b649-399b6b4be535	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:38
01a2d151-077f-75ce-8d53-077f45fca6b1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:38
01a2d151-0782-72b4-a29c-eb1c08c375b9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:38
01a2d151-0784-7e5d-ba42-8b749bcdb1fb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:38
01a2d151-0787-7b1d-a0e3-441edd8659b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:38
01a2d151-078a-779a-ad9e-29920b05a068	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:38
01a2d151-078d-732e-adc1-575e744b19db	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:38
01a2d151-0792-7942-aa87-d1437ecc5f3d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:38
01a2d151-0799-7245-bda5-cea7898ef707	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:38
01a2d151-079f-7517-adb3-f45ef5261503	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:38
01a2d151-07a4-7c5a-b16a-c5e7a6add066	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:38
01a2d151-07aa-760f-948c-044426c60eb8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:38
01a2d151-07af-7be3-a43b-90fd002c64c5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:38
01a2d151-07b5-74f8-8a3d-f6a5d22c3d25	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Susu	2027-01-01 19:54:38
01a2d151-07ba-7bef-bf53-1b361b111f20	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:38
01a2d151-07bf-7a6a-a6a1-21c3f8c46d5a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Buku	2027-01-01 19:54:38
01a2d151-07c4-7a42-81da-4465e4cca552	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:38
01a2d151-07c9-777f-b22a-793711f22177	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bioskop	2027-01-01 19:54:38
01a2d151-07cc-75f6-82ab-6d3101e42ea2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:38
01a2d151-07cf-73e9-8092-305c346a54e1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:38
01a2d151-07d2-7068-bfda-71d394a13337	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:38
01a2d151-07f3-7bd0-bd6e-dfd636e92857	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	credit_payments.insert	\N	2027-01-01 19:54:38
01a2d151-0823-751a-83d8-c024e1784858	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0824-78ee-a675-26164aba1123	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0825-7cdf-96da-a47e59e1c7f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0827-70e9-b020-31b014ec8175	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0828-7370-8bb4-0a83e15afc69	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0829-75bd-9d36-cadd51408ccb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-082a-7970-b59c-02a800d0b661	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-082b-7bf8-a89b-12df7a2ac7d4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-082c-7e6a-99fb-b8ee41d27bda	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:38
01a2d151-0887-765e-94a3-f5bcd5191ba7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:38
01a2d151-088d-7c3b-bb7e-f52caa7f5ffb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:38
01a2d151-0894-7372-b81d-aad8799c824c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:38
01a2d151-0897-7d45-942a-86067d73ba55	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:38
01a2d151-089b-7d59-9297-6a21966de6b3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:38
01a2d151-08a1-792e-a73d-1c065ab7137e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:38
01a2d151-08a7-756e-b41b-b85b040d9438	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:39
01a2d151-08ac-7bb3-8510-02d23095208a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:39
01a2d151-08b2-703c-b55a-40a8c014125c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:39
01a2d151-08b7-7ab9-aef2-673e645a3452	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:39
01a2d151-08bd-7a4f-b1fb-b1db589488f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:39
01a2d151-08c3-7342-8b3e-fd772396eb3f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:39
01a2d151-08c8-75b2-8556-e21e12640b27	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:39
01a2d151-08cd-750a-b4d2-3180fc90997f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-08d0-7297-8d7c-9bd89711137f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-08d3-7567-98cb-4deb77cee2a7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:39
01a2d151-08d6-735a-8117-ad7a337131b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:39
01a2d151-08d8-7e7d-9fcb-ae608f640701	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-08db-7be3-90e0-a5618bdaa1cf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-08de-7981-b561-45faf338ce70	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:39
01a2d151-08e1-770d-a792-f1f42452e4c7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:39
01a2d151-08e4-751e-8b41-d57cccbfec37	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:39
01a2d151-08e7-727d-912d-96aa95a48360	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:39
01a2d151-08e9-7c78-9f35-44c6d0f4f307	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:39
01a2d151-08ec-7837-976e-320dc4376610	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-08ef-73ee-8970-74ac0bbb5659	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-08f1-7ef6-a516-df1b3ca15503	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-08f4-7a5c-9a5a-54ee2c40e546	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-08f7-7915-99ba-fa10553b9295	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:39
01a2d151-08fa-76a5-80c1-5b58dd8ae62a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:39
01a2d151-08fd-727b-934f-0ea706dc6b81	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:39
01a2d151-0902-78c0-9ef8-ea848debe731	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0909-71f5-8f08-6984360d95fd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0910-7370-92c3-7977430c509b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0916-742c-9c4c-ba590f1bee3f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:39
01a2d151-091b-7b9e-b994-6db94054f728	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:39
01a2d151-0920-7644-8eda-bc5164987c25	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:39
01a2d151-0924-7d9b-bb5b-8a91de459a44	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:39
01a2d151-092c-79af-81d5-03270a1b4483	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:39
01a2d151-0931-7beb-8248-c9179b208299	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Buku	2027-01-01 19:54:39
01a2d151-0938-75bd-863b-bf1b3cd57923	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:39
01a2d151-093d-764d-9c4e-de8947c06989	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bioskop	2027-01-01 19:54:39
01a2d151-0940-72c7-b795-24354944f3a4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:39
01a2d151-0942-7eff-96d2-e0fdb2cb223f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:39
01a2d151-0945-797a-a94e-94beb7a238c0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:39
01a2d151-0963-75a5-96d7-de4cb880a2ae	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kipas dan rak dapur	2027-01-01 19:54:39
01a2d151-0997-7f5d-aafa-2b0cdbe17004	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0999-7b7a-8769-a24a978b6daa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-099b-718f-97f3-2f0b83157228	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-099c-76ce-971a-ec2a8bef0953	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-099d-7b12-9534-9af0ebbb4b53	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-099f-70fb-8fba-961dcebcbb65	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-09a0-724b-8648-d07a4ab3ed9a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-09a1-72f0-b073-6fabc1232e42	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-09a2-73d7-8692-61b78083b39f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0a07-7544-b9da-41e829dac5bb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:39
01a2d151-0a0e-73f5-9494-5ab752492ef2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:39
01a2d151-0a15-7ba5-afb1-62e7bc610719	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:39
01a2d151-0a1a-7443-84bd-ebbf9230a760	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:39
01a2d151-0a1e-7975-b524-9443a408ac29	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:39
01a2d151-0a24-7dbb-bbba-4cb9592c93c3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:39
01a2d151-0a2b-72ca-b65d-98b47a06a5a3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:39
01a2d151-0a30-752e-9fb9-266472d25616	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:39
01a2d151-0a35-788a-ade1-7df6a82d8aff	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:39
01a2d151-0a3c-7826-b2b2-569f42886da2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:39
01a2d151-0a41-797a-9ac0-83c41f17028a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:39
01a2d151-0a46-78f1-8de7-464231d5ee9d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:39
01a2d151-0a4b-76eb-b8c6-4d6f21af4aac	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Beras dan minyak	2027-01-01 19:54:39
01a2d151-0a50-7391-a018-ee2d6d33df24	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-0a53-77de-98df-a86307df769f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:39
01a2d151-0a56-7d23-8af9-c6ba91f38ad7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-0a5a-7393-9064-09054dc6ce83	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:39
01a2d151-0a5d-79df-8943-4f3b1556613b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-0a61-71fe-9fe7-d383bd330b3d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:39
01a2d151-0a64-7382-b3b8-8173deb13699	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:39
01a2d151-0a67-779a-8f25-551a2ac7969b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:39
01a2d151-0a6a-72ec-9f4e-272351149bf2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:39
01a2d151-0a6d-7278-b8d2-d7b6effad6d7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:39
01a2d151-0a70-7248-a114-07512705f9ab	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:39
01a2d151-0a72-7f41-b3eb-617982d79ea5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-0a75-7ae3-8b27-c81d613e1cef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-0a78-76d3-a437-b34c812c32a5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-0a7b-72ef-8e8d-14b11428b640	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-0a7d-7ea1-b99e-1fa8ea40e850	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:39
01a2d151-0a80-7899-a20c-2c8891f4881c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:39
01a2d151-0a83-78c4-a128-a43d726d52c0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:39
01a2d151-0a88-778e-9db0-9e40ddc3778b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0a8d-70e5-904a-832eb45db064	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:39
01a2d151-0a91-7a73-bb6e-bda51d791a33	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Uang saku	2027-01-01 19:54:39
01a2d151-0a96-7998-9ad8-1558a68ea838	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0a9b-7adb-b69c-7e58225887a8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:39
01a2d151-0aa0-7906-8baa-fb1846def0ca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:39
01a2d151-0aa5-75c9-9db1-492ace2c039c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:39
01a2d151-0aa9-7f25-b52e-c22bbe8df75d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:39
01a2d151-0aaf-712a-af15-ba6033627e4b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Futsal	2027-01-01 19:54:39
01a2d151-0ab4-7214-810c-f0b3f0b87f40	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:39
01a2d151-0ab9-72a7-8566-2184e6cd48ea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bioskop	2027-01-01 19:54:39
01a2d151-0abc-7843-a3ed-388d3bac6c4c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:39
01a2d151-0abf-79c9-9928-d426ad91ad8d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:39
01a2d151-0ac2-7845-bec9-0d969b993a10	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:39
01a2d151-0ac6-717e-b5d9-bc5094f9bb1e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Proyek sampingan	2027-01-01 19:54:39
01a2d151-0ad9-743e-925b-6b79416c8814	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	credit_payments.insert	\N	2027-01-01 19:54:39
01a2d151-0b10-7c9b-b23c-9474294f8a04	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b12-7324-be9c-a8f08b6e77f8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b13-76e0-864c-9f0bbcd0cdfc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b14-7b8e-8178-72cf25256350	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b15-7bef-9fb6-eabb10f468e1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b16-7c02-88b9-94875b6a748a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b17-7b8e-a820-c7b2398a0db6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b18-7d78-ab68-8e06d9001005	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b1a-7460-be0b-7b3e984a2185	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0b73-78e7-88f7-113b8f4c2169	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Uang belanja	2027-01-01 19:54:39
01a2d151-0b7a-7692-814b-8084201e5659	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Isi saldo e-wallet	2027-01-01 19:54:39
01a2d151-0b80-7f4c-8403-8a09e4a115d9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tarik tunai	2027-01-01 19:54:39
01a2d151-0b84-7b4c-86ad-4aa0d40e7516	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Menabung	2027-01-01 19:54:39
01a2d151-0b88-715c-8ce2-4bbbaa1741f7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bayar kartu kredit	2027-01-01 19:54:39
01a2d151-0b8d-71e9-911e-652b429865ee	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:39
01a2d151-0b92-7a3e-b190-ce714d03704f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Pasar	2027-01-01 19:54:39
01a2d151-0b97-7e01-ad9e-dfe249dc30ad	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:39
01a2d151-0b9d-70f8-8b34-e6c9115d60d1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:39
01a2d151-0ba2-7522-a5ce-f811b352850d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Ikan dan ayam	2027-01-01 19:54:39
01a2d151-0ba7-798b-8abe-eb7fa56253da	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Sayur dan buah	2027-01-01 19:54:39
01a2d151-0bac-7e75-a808-22f6142d747b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:39
01a2d151-0bb2-717d-9287-cca08098011d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Belanja mingguan	2027-01-01 19:54:39
01a2d151-0bb6-7db6-ae67-128cbd9b8da5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-0bb9-77a2-9766-3647c210cc2a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-0bbc-75a4-8249-26c582ffecfa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-0bbf-713a-8ebf-05c059a0b6fe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-0bc1-7b63-a11f-c44606fe67aa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan siang	2027-01-01 19:54:39
01a2d151-0bc4-770c-a8ea-113322cb5404	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Sarapan	2027-01-01 19:54:39
01a2d151-0bc7-7228-b7a2-e7cfdf6636e6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:39
01a2d151-0bca-775a-8686-7572aa67b6c1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Camilan	2027-01-01 19:54:39
01a2d151-0bcd-7217-8c30-a864c2664be6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kopi	2027-01-01 19:54:39
01a2d151-0bd0-7226-a2ca-8121706f0af7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:39
01a2d151-0bd2-7edf-bd1e-a777b11758bc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Makan bersama keluarga	2027-01-01 19:54:39
01a2d151-0bd5-7ad0-9c91-552d6cf28ef8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-0bd8-76e0-8301-bacc314f133a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-0bdb-7401-a950-576c5d103640	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-0bde-755f-869a-83dc66fc16ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bensin	2027-01-01 19:54:39
01a2d151-0be1-73f7-a8d7-329f54e87ab8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Parkir	2027-01-01 19:54:39
01a2d151-0be4-7237-b2cd-f2133144679c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:39
01a2d151-0be6-7d78-ad2d-2258de6c2a1c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Tol	2027-01-01 19:54:39
01a2d151-0beb-7966-a79c-1609f719c81c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0bf0-7677-9b23-2c5d20baced6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0bf4-7ec9-8b73-a01a88f952be	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0bf9-7f3b-81c6-509d3d6da523	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Bekal	2027-01-01 19:54:39
01a2d151-0bfe-77be-adcc-47502a93d176	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Les renang	2027-01-01 19:54:39
01a2d151-0c03-794c-b12f-901cc9649f1d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:39
01a2d151-0c08-7a8d-97ee-11f94ac29894	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Popok	2027-01-01 19:54:39
01a2d151-0c0d-78bf-9b27-46fa5a4e536f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Perawatan diri	2027-01-01 19:54:39
01a2d151-0c11-77f4-b755-f61d8e761029	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Futsal	2027-01-01 19:54:39
01a2d151-0c16-79ae-b8a8-07fa04d2df38	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	transactions.insert	Apotek	2027-01-01 19:54:39
01a2d151-0c1b-7225-b2b3-b2ee8758e534	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Bioskop	2027-01-01 19:54:39
01a2d151-0c1d-79d3-9e62-dce3d2a17899	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Kiriman orang tua	2027-01-01 19:54:39
01a2d151-0c20-71b2-a965-cce326dc0ffc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:39
01a2d151-0c22-784a-ba67-ce5212120eb1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	transactions.insert	Infak	2027-01-01 19:54:39
01a2d151-0c32-7664-9d35-b33d74904cb5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	credit_payments.insert	\N	2027-01-01 19:54:39
01a2d151-0c5d-7043-9578-aee5ecf4ea99	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c5e-7370-94bb-ff0d1113a750	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c5f-748e-839d-1d1b646e2bea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c60-75fb-aabe-cb1e9bdc848e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c61-77be-a565-1c3579a2e5f5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c62-79e7-aa53-d66c804665d9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c63-7b00-b357-f5878a721165	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c64-7c50-ac90-b5d0d5f2bf7d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c65-7de7-9a1a-0009707e1088	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	budgets.insert	\N	2027-01-01 19:54:39
01a2d151-0c94-7433-aef7-25fa17b8485c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	family_members.insert	Bima Contoh	2027-01-01 19:54:40
01a2d151-0c95-791b-95ac-13ca5e839b22	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	family_members.insert	Rina Contoh	2027-01-01 19:54:40
01a2d151-0c96-7c37-b574-7dfea858ef90	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	family_members.insert	Dito Contoh	2027-01-01 19:54:40
01a2d151-0c98-714d-924e-1d904f6dd093	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	family_members.insert	Lala Contoh	2027-01-01 19:54:40
01a2d151-0cda-7c9d-abd2-ec3bd66b1378	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	accounts.insert	Rekening pribadi Rina	2027-01-01 19:54:40
01a2d151-0ce1-7454-b754-60c3f16b9d70	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Pesanan kue	2027-01-01 19:54:40
01a2d151-0ce6-722e-8145-b95cbc27a26f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Salon	2027-01-01 19:54:40
01a2d151-0cea-7ef3-876d-53085595a619	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Arisan	2027-01-01 19:54:40
01a2d151-0cef-7874-9d7d-991d357693a8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Pesanan kue	2027-01-01 19:54:40
01a2d151-0cf4-7b12-a00d-4033204e7128	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Salon	2027-01-01 19:54:40
01a2d151-0cfa-7250-9675-346b14ce2682	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Arisan	2027-01-01 19:54:40
01a2d151-0cfe-7991-a5ab-57a145fa2ec0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Pesanan kue	2027-01-01 19:54:40
01a2d151-0d03-7857-95d3-6401415a6695	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Salon	2027-01-01 19:54:40
01a2d151-0d07-7e6d-9b35-8f1f3bba714b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	transactions.insert	Arisan	2027-01-01 19:54:40
01a2d151-0d0a-7cf9-a235-cf0eb28eb007	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	goals.insert	Tabungan kejutan	2027-01-01 19:54:40
01a2d151-0d10-7531-b72d-0cb9e6ad8698	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	accounts.insert	Dompet pribadi Bima	2027-01-01 19:54:40
01a2d151-0d15-7990-8433-a4753d792387	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	transactions.insert	Sewa lapangan	2027-01-01 19:54:40
01a2d151-0d19-7e12-8090-b17ccddadfca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	transactions.insert	Sewa lapangan	2027-01-01 19:54:40
01a2d151-0d1e-73b0-9dc9-93c143cc042a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	transactions.insert	Sewa lapangan	2027-01-01 19:54:40
01a2d151-0d23-77a0-98e8-43d4570b4e43	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fa00-732f-9d7b-45c8d7795f1a	accounts.insert	Uang saku	2027-01-01 19:54:40
01a2d151-0d28-7ac5-b0b8-9d0cdd2fee9e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Uang saku bulanan	2027-01-01 19:54:40
01a2d151-0d2d-7096-a466-982895a92728	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Jajan	2027-01-01 19:54:40
01a2d151-0d31-7ca0-978c-a003a9e65d9c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Kartu mainan	2027-01-01 19:54:40
01a2d151-0d36-781d-a323-fcd8f043dd6c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Uang saku bulanan	2027-01-01 19:54:40
01a2d151-0d3b-7379-bf4a-e2e8ea3eb58d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Jajan	2027-01-01 19:54:40
01a2d151-0d3f-7b98-91dc-06962c7d9fd4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Kartu mainan	2027-01-01 19:54:40
01a2d151-0d44-77be-bdf5-24e8c31a121d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Uang saku bulanan	2027-01-01 19:54:40
01a2d151-0d48-7dbe-8efb-5895bafc65f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Jajan	2027-01-01 19:54:40
01a2d151-0d4d-7575-aeec-f9de64952db9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	transactions.insert	Kartu mainan	2027-01-01 19:54:40
01a2d151-0d50-721c-b398-8250eb1f25c3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	goals.insert	Sepeda baru	2027-01-01 19:54:40
\.


--
-- Data for Name: beneficiaries; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.beneficiaries (id, household_id, created_by, name, icon, is_archived, created_at, updated_at) FROM stdin;
01a2d150-f823-7aac-8d3f-57d026f1c3b2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	Rumah tangga	house	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f826-7a97-a1aa-38612c3c7879	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	Pribadi	user	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f827-7ea7-871b-059faa48d3c5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	Istri	heart	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f829-7210-8f49-f8f2035f8390	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	Anak 1	baby	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f82a-7799-b6c7-502c01f96cd8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	Anak 2	baby	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f82b-7bb6-8589-32912507bbef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	Orang tua	users	f	2027-01-01 19:54:34	2027-01-01 19:54:34
\.


--
-- Data for Name: budgets; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.budgets (id, household_id, created_by, private_to, category_id, period, amount, created_at, updated_at) FROM stdin;
01a2d150-fca6-7414-8dce-d5824a2b372a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-02-01	16500000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fca9-7462-a1e9-50a7c6724fb8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-02-01	1300000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcaa-7c2d-82fb-2d4e6db5b280	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-02-01	900000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcac-7256-97ec-ee796ae98e7c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-02-01	250000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcad-7820-b903-546aee9bcb3c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-02-01	750000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcae-7c49-8dcc-1618c777879b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-02-01	1700000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcb0-7449-8390-4acb94d484c2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-02-01	1400000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcb1-76d4-aea7-987a56901319	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-02-01	250000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcb2-7a7e-b4ea-a940685f3ab0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-02-01	200000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fe04-76a7-90d7-e7a3cea1b13c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-03-01	16500000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe05-7a35-aa3b-6fef4e4f3928	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-03-01	1300000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe06-7c49-afd1-6b49456922ee	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-03-01	900000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe07-7d8d-8ef5-c672ae277b58	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-03-01	250000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe08-7e76-8dde-1e03f654dffe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-03-01	750000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe0a-7102-8ef1-7b478d27dd77	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-03-01	1700000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe0b-7185-8c7c-b010a1a5af32	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-03-01	1400000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe0c-7235-b08e-0b87c5500293	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-03-01	250000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe0d-73b6-99f1-ab1050c59d57	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-03-01	200000.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-ff71-7ef5-8323-ec479c8167a2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-04-01	16500000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff73-7191-9a28-771da96ffbd6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-04-01	1300000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff74-729f-b671-85a3dea89046	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-04-01	900000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff75-739d-a565-9a85d7963da8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-04-01	250000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff76-7589-b2af-66718982f636	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-04-01	750000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff77-7604-a3f7-e7ad7c7a0bb1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-04-01	1700000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff78-76cc-ae5d-b568b435308b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-04-01	1400000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff79-7800-8482-70bbe940d24f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-04-01	250000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff7a-798d-ab42-5f62b7223cf9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-04-01	200000.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d151-00e1-7ab0-a23e-f6bbe62cf25a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-05-01	16500000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00e2-7e14-b24f-d1f6fe7a33da	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-05-01	1300000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00e4-716c-8284-572255b2f8e6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-05-01	900000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00e5-72b8-bd22-a6e1489fd39e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-05-01	250000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00e6-7487-b159-1ebca4faee3f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-05-01	750000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00e7-75c2-8730-a480fb5ded71	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-05-01	1700000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00e8-76c8-a661-2d769c05ca96	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-05-01	1400000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00e9-7824-aad2-5f5e215c2e14	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-05-01	250000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00ea-7a35-ada4-9ce01c829338	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-05-01	200000.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-024f-746e-84ae-451a6f8ff643	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-06-01	16500000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0250-7aa7-807e-85fbd70dcb48	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-06-01	1300000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0252-7083-a4a1-85284e718b57	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-06-01	900000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0253-74f5-9ae4-4a0dd444ba20	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-06-01	250000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0254-78d4-91c1-aece3e179896	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-06-01	750000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0255-7c35-a257-654799e5efe7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-06-01	1700000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0256-7d1e-86e5-e8b71136f4f1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-06-01	1400000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0258-7235-b841-c4df826ae8e5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-06-01	250000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0259-7835-b00d-72a89c891686	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-06-01	200000.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-03c9-701c-a7ec-b6a76725c060	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-07-01	16500000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03ca-7378-a10e-93aa5870a27d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-07-01	1300000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03cb-74ac-9905-83ad8431325a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-07-01	900000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03cc-7747-a7f9-c24a27d0008f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-07-01	250000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03cd-7a97-923f-d8bce1781358	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-07-01	750000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03ce-7c72-92cc-5dc9ad769cd4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-07-01	1700000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03cf-7f2f-a456-85d5e5d6be7a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-07-01	1400000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03d1-7122-9144-fee3251f1301	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-07-01	250000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03d2-72f1-b620-c627b3aaa640	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-07-01	200000.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0543-775c-84ec-543f72455aff	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-08-01	16500000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0544-7b53-b865-78fab4a7b450	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-08-01	1300000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0545-7c3d-a176-074a69a890ca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-08-01	900000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0546-7bc2-9044-340845310ffa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-08-01	250000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0547-7a45-afd3-9c834d6827b7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-08-01	750000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0548-79a5-96ec-2cb00b346122	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-08-01	1700000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0549-7943-9f9d-a8bcb84ade3a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-08-01	1400000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-054a-78e5-a5bd-1fbed8fff18d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-08-01	250000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-054b-792b-8408-510e7d874f0a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-08-01	200000.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-06b5-7c83-972e-0bb7a85ab8ac	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-09-01	16500000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06b7-72dd-903f-0e76559cfbb2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-09-01	1300000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06b8-770e-b3a8-d977a9b7f519	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-09-01	900000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06b9-7bb2-8b44-b2ef667af361	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-09-01	250000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06bb-7208-8423-699896bf4c8c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-09-01	750000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06bc-7641-85f4-e1ddf0a91631	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-09-01	1700000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06be-7041-a65a-547ac5b8ff87	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-09-01	1400000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06bf-7ab4-899a-c43ecaa16996	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-09-01	250000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06c1-7391-b7d3-f88527446ff7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-09-01	200000.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0822-787e-ab90-719985cf464f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-10-01	16500000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0823-7cb4-8b19-355618765314	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-10-01	1300000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0825-70d4-95a2-75c291e209e2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-10-01	900000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0826-74fd-990a-ed937f3b00e1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-10-01	250000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0827-77db-a052-e792b75adbc9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-10-01	750000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0828-7a4d-9294-e768625c6578	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-10-01	1700000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0829-7e10-9043-e3e3f6bb6f1f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-10-01	1400000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-082b-7112-bde7-4f9e434c51a8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-10-01	250000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-082c-7399-a0c5-44e8d452b94d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-10-01	200000.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0997-74e1-bb20-c277b6dbee1b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-11-01	16500000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0998-7b4f-8b96-62a4e58db52f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-11-01	1300000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-099a-748f-b81b-1c1d2b0b0a4a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-11-01	900000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-099b-7ad0-9775-473db26598ca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-11-01	250000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-099c-7e5a-90c8-cbe0b31e6587	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-11-01	750000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-099e-7322-b1a0-e91a779d8d24	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-11-01	1700000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-099f-76d4-afcc-cd0e1051cee7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-11-01	1400000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-09a0-7820-9f1c-d2f5a656cc1e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-11-01	250000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-09a1-793f-b6bc-57b8bb6abbd7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-11-01	200000.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0b10-7045-8ebf-756b208005de	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2026-12-01	16500000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b11-7591-a744-a799aaf6e7a7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2026-12-01	1300000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b12-7a93-8c3e-af320a1d79fc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2026-12-01	900000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b13-7de7-8380-288464505cb8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2026-12-01	250000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b15-71a1-b620-73cd20ddde55	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2026-12-01	750000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b16-7266-8b1d-68cadf582559	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2026-12-01	1700000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b17-713b-94ff-33981b87128a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2026-12-01	1400000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b18-7262-aa70-4b273cb75b10	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2026-12-01	250000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b19-7814-bd37-1709c33be1c6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2026-12-01	200000.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0c5c-73f7-912d-cbd8d7badc5a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82d-73ae-96ce-065364d66e82	2027-01-01	16500000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c5d-7743-aefa-d45a764ff564	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	2027-01-01	1300000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c5e-79ba-9edb-febf12f43f39	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f837-7608-ba75-331507b28fca	2027-01-01	900000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c5f-7b06-99df-48cf702d4ab6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	2027-01-01	250000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c60-7c9b-bed2-fedae801202e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	2027-01-01	750000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c61-7f26-be2e-7bcfbb849597	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83f-775c-a46c-52e1222604af	2027-01-01	1700000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c63-7133-bd80-74f8cdc24582	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	2027-01-01	1400000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c64-71df-af86-ab6df6778b2d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	2027-01-01	250000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c65-731a-9e58-f52929bbc258	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f846-74c4-9e2e-025859e51be5	2027-01-01	200000.00	2027-01-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: cache; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.cache (key, value, expiration) FROM stdin;
\.


--
-- Data for Name: cache_locks; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.cache_locks (key, owner, expiration) FROM stdin;
\.


--
-- Data for Name: categories; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.categories (id, household_id, created_by, parent_id, beneficiary_id, type, code, name, icon, system_key, analysis_class, is_archived, created_at, updated_at) FROM stdin;
01a2d150-f82d-73ae-96ce-065364d66e82	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	income	4-1000	Gaji	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f82f-787e-b163-4475cc742b71	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f827-7ea7-871b-059faa48d3c5	income	4-1100	Penghasilan istri	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f830-7c6a-8951-38618eae0fa7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	income	4-1200	Bonus & THR	sparkles	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f831-7eb8-8ea7-a4e871e81997	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	income	4-1300	Usaha	store	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f833-705a-ada8-ca5068f925b0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	income	4-1400	Hasil investasi	trending-up	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f834-7195-954f-40907e6fa355	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	income	4-1500	Pendapatan sewa	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f835-72c8-a78a-2cc399213720	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	income	4-1600	Pemasukan lain	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f836-7666-be0a-f78e4a7cd86a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-1000	Belanja dapur	shopping-basket	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f837-7608-ba75-331507b28fca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-1100	Makan & minum	utensils	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f838-7578-aef1-4dfae11b5bbc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-1200	Tagihan & utilitas	plug	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f839-762d-906d-2b9d64d3d17f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-1300	Internet & langganan	wifi	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f83a-7747-be66-b3500a477590	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-1400	Tempat tinggal	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f83b-79e7-b275-513ddccee1cf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-1500	Transportasi	car	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f83c-7ae9-8bab-efafb9364e20	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f826-7a97-a1aa-38612c3c7879	expense	5-2000	Suami	user	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f83e-70fd-8eac-a82cd75879a3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f827-7ea7-871b-059faa48d3c5	expense	5-2100	Istri	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2200	Anak 1	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2300	Anak 2	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f842-79a1-b729-6fcfa8962437	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-3000	Kesehatan	heart-pulse	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f843-7c8b-abfb-2db9b8a11915	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-3100	Pajak & asuransi	shield	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f844-7bce-8440-6a9a7c9c423b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-3200	Keluarga & sosial	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f846-74c4-9e2e-025859e51be5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-3300	Hiburan & liburan	gamepad-2	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f847-7b47-bd5d-eb43a554cf17	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-3400	Belanja pribadi	shopping-bag	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f848-7edd-b9d0-ea02e500cf5b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-3500	Hewan peliharaan	paw-print	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84a-7439-bfcc-35abeb200c8b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-3600	Keperluan kerja	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84b-7585-9562-d29bf27ee687	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-3900	Lainnya	ellipsis	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-75b8-96b4-368bd188e636	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f82d-73ae-96ce-065364d66e82	\N	income	4-1001	Gaji pokok	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-783c-9ded-77dd5533b40a	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f82d-73ae-96ce-065364d66e82	\N	income	4-1002	Tunjangan	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7881-a9ea-35ed51b22e1c	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f82d-73ae-96ce-065364d66e82	\N	income	4-1003	Lembur	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-78b5-8576-87f985487d51	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f82d-73ae-96ce-065364d66e82	\N	income	4-1004	Uang makan & transport	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-78e5-b9a6-a197bfeedc8c	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f82f-787e-b163-4475cc742b71	01a2d150-f827-7ea7-871b-059faa48d3c5	income	4-1101	Gaji istri	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7917-8859-9c45579333e7	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f82f-787e-b163-4475cc742b71	01a2d150-f827-7ea7-871b-059faa48d3c5	income	4-1102	Usaha istri	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7948-a6aa-f26695511d66	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f82f-787e-b163-4475cc742b71	01a2d150-f827-7ea7-871b-059faa48d3c5	income	4-1103	Bonus istri	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-798b-b0b7-f17baa3ec9cd	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f830-7c6a-8951-38618eae0fa7	\N	income	4-1201	THR	sparkles	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-79bc-bd8f-1be9041f163a	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f830-7c6a-8951-38618eae0fa7	\N	income	4-1202	Bonus tahunan	sparkles	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-79ed-b820-4e2c42c493cd	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f830-7c6a-8951-38618eae0fa7	\N	income	4-1203	Insentif & komisi	sparkles	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7a1d-9529-0de6bd514348	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f831-7eb8-8ea7-a4e871e81997	\N	income	4-1301	Penjualan	store	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7a4d-8a69-7f677d44f4ba	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f831-7eb8-8ea7-a4e871e81997	\N	income	4-1302	Proyek & jasa lepas	store	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7a7c-b725-716e1d7101ee	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f831-7eb8-8ea7-a4e871e81997	\N	income	4-1303	Bagi hasil usaha	store	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7aad-adba-d901a3bf619d	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f833-705a-ada8-ca5068f925b0	\N	income	4-1401	Dividen	trending-up	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7adc-addb-4ddf53f041d9	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f833-705a-ada8-ca5068f925b0	\N	income	4-1402	Bunga tabungan & deposito	trending-up	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7b0b-8f48-058724844566	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f833-705a-ada8-ca5068f925b0	\N	income	4-1403	Kupon obligasi	trending-up	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7b45-8491-3b9080f84b28	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f833-705a-ada8-ca5068f925b0	\N	income	4-1404	Bagi hasil P2P	trending-up	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7b74-a66c-56e32ea22681	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f834-7195-954f-40907e6fa355	\N	income	4-1501	Sewa rumah & kos	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7ba0-bad5-ea0e5a4f9b93	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f834-7195-954f-40907e6fa355	\N	income	4-1502	Sewa kendaraan	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7bcd-8060-ec9d0d9dc928	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f835-72c8-a78a-2cc399213720	\N	income	4-1601	Hadiah & pemberian	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7bfb-9ffe-22e0599b9785	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f835-72c8-a78a-2cc399213720	\N	income	4-1602	Cashback & poin	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7c29-a694-d1a47ec0a726	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f835-72c8-a78a-2cc399213720	\N	income	4-1603	Pengembalian pajak	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7c56-a9b4-36100cc7daaa	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f835-72c8-a78a-2cc399213720	\N	income	4-1604	Penjualan barang bekas	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7c84-9e2e-ab6e85a563be	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f835-72c8-a78a-2cc399213720	\N	income	4-1605	Klaim asuransi	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7cb2-8c90-33d840d57a97	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f835-72c8-a78a-2cc399213720	\N	income	4-1606	Pensiun	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7ce3-adec-ee193736b8fb	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f835-72c8-a78a-2cc399213720	\N	income	4-1607	Beasiswa & bantuan	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7d10-bb75-760d2e9bb553	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f835-72c8-a78a-2cc399213720	\N	income	4-1608	Warisan	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	\N	expense	5-1001	Beras & bahan pokok	shopping-basket	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	\N	expense	5-1002	Lauk, sayur & buah	shopping-basket	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7dac-a438-96ddaf2bada7	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	\N	expense	5-1003	Bumbu & minyak goreng	shopping-basket	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7ddb-82a5-1cf89b8e8576	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	\N	expense	5-1004	Susu, telur & sarapan	shopping-basket	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7e13-bed0-c6d7bddb0591	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	\N	expense	5-1005	Air minum galon	shopping-basket	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f84f-7f4d-a271-61b06ab4f3c9	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f836-7666-be0a-f78e4a7cd86a	\N	expense	5-1006	Gas elpiji	shopping-basket	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f837-7608-ba75-331507b28fca	\N	expense	5-1101	Makan di luar	utensils	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-706b-83c5-479b221b37b3	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f837-7608-ba75-331507b28fca	\N	expense	5-1102	Pesan antar	utensils	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f837-7608-ba75-331507b28fca	\N	expense	5-1103	Kopi & camilan	utensils	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	\N	expense	5-1201	Listrik	plug	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-70fb-9e70-82e07608818c	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	\N	expense	5-1202	Air PDAM	plug	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7132-be8c-488152e2ab0f	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	\N	expense	5-1203	Iuran kebersihan & keamanan	plug	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-716e-b525-f11d8a3e4519	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f838-7578-aef1-4dfae11b5bbc	\N	expense	5-1204	Iuran RT/RW	plug	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f839-762d-906d-2b9d64d3d17f	\N	expense	5-1301	Internet rumah	wifi	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-71cc-b31c-0d67fbdc17b7	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f839-762d-906d-2b9d64d3d17f	\N	expense	5-1302	Pulsa & paket data	wifi	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-71fc-b0e3-d0ecd7b28540	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f839-762d-906d-2b9d64d3d17f	\N	expense	5-1303	Streaming & musik	wifi	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7230-a8f4-c7a7bc5d4364	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f839-762d-906d-2b9d64d3d17f	\N	expense	5-1304	Aplikasi & penyimpanan awan	wifi	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-725d-b8b5-8bb0fded2939	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83a-7747-be66-b3500a477590	\N	expense	5-1401	Sewa rumah	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-728c-8c40-434c24e87af6	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83a-7747-be66-b3500a477590	\N	expense	5-1402	Perbaikan & renovasi	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-72c1-aec5-5fc4d45cba69	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83a-7747-be66-b3500a477590	\N	expense	5-1403	Perabot & peralatan rumah	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-72f4-9f0c-9f24d457d3c2	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83a-7747-be66-b3500a477590	\N	expense	5-1404	Perlengkapan kebersihan	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7328-b787-ea7bc087bdc1	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83a-7747-be66-b3500a477590	\N	expense	5-1405	Asisten rumah tangga	house	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	\N	expense	5-1501	Bensin	car	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	\N	expense	5-1502	Parkir & tol	car	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-73c5-a7ad-028b598ffcda	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	\N	expense	5-1503	Servis & suku cadang	car	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-740c-9cde-89f804ddd0ed	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	\N	expense	5-1504	Ojek & taksi online	car	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7440-a941-1ffcf944d8d8	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	\N	expense	5-1505	Angkutan umum	car	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7481-88b9-c13b88fcdbba	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83b-79e7-b275-513ddccee1cf	\N	expense	5-1506	Cuci kendaraan	car	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-74b2-8f0e-0f6008763c38	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83c-7ae9-8bab-efafb9364e20	01a2d150-f826-7a97-a1aa-38612c3c7879	expense	5-2001	Uang saku suami	user	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7536-b5e0-051525734d42	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83c-7ae9-8bab-efafb9364e20	01a2d150-f826-7a97-a1aa-38612c3c7879	expense	5-2002	Pakaian & sepatu	user	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7575-95f4-00b15cd1a166	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83c-7ae9-8bab-efafb9364e20	01a2d150-f826-7a97-a1aa-38612c3c7879	expense	5-2003	Perawatan diri	user	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83c-7ae9-8bab-efafb9364e20	01a2d150-f826-7a97-a1aa-38612c3c7879	expense	5-2004	Hobi & olahraga	user	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-75e0-80e3-51d20d8e837a	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83c-7ae9-8bab-efafb9364e20	01a2d150-f826-7a97-a1aa-38612c3c7879	expense	5-2005	Pengembangan diri	user	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-762e-8552-cebb9f3f2a18	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	01a2d150-f827-7ea7-871b-059faa48d3c5	expense	5-2101	Uang belanja istri	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-765e-bfb4-ff1e63a43f3a	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	01a2d150-f827-7ea7-871b-059faa48d3c5	expense	5-2102	Pakaian & aksesori	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	01a2d150-f827-7ea7-871b-059faa48d3c5	expense	5-2103	Kosmetik & perawatan diri	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-76bf-976b-ab038150d08e	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	01a2d150-f827-7ea7-871b-059faa48d3c5	expense	5-2104	Hobi & olahraga	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-76ef-9191-4ee571cee230	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	01a2d150-f827-7ea7-871b-059faa48d3c5	expense	5-2105	Arisan & kegiatan sosial	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7722-9a5d-743f4de06d4b	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	01a2d150-f827-7ea7-871b-059faa48d3c5	expense	5-2106	Pengembangan diri	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7752-acef-629ee38f7370	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83e-70fd-8eac-a82cd75879a3	01a2d150-f827-7ea7-871b-059faa48d3c5	expense	5-2107	Kesehatan wanita	heart	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2201	Uang sekolah (SPP)	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-77b1-816f-c7cec5dbada8	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2202	Uang pangkal & daftar ulang	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-77e0-aae3-a3aad08d39dd	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2203	Buku & alat tulis	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-781d-a864-42a2906e21fb	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2204	Seragam & sepatu	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2205	Les & ekstrakurikuler	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2206	Uang saku & bekal	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-78ae-a18a-ce5ca71ccdb6	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2207	Antar jemput	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-78dd-915e-5d913044fe78	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2208	Pengasuh & daycare	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-790b-beba-74b9e440d867	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2209	Popok & susu	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7951-822a-8e0a06bc5ac7	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2210	Kesehatan & imunisasi	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7981-a199-42a53ae991bf	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2211	Pakaian	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-79b0-b627-9824be874af9	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2212	Mainan & hiburan	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-79e0-9368-9868d0a10306	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2213	Ulang tahun & hadiah	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7a20-aeaf-a3e38d31114b	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f83f-775c-a46c-52e1222604af	01a2d150-f829-7210-8f49-f8f2035f8390	expense	5-2214	Kebutuhan lain	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7a53-9079-8fd85c9710c1	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2301	Uang sekolah (SPP)	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7a81-bcd4-6b182dcdf2af	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2302	Uang pangkal & daftar ulang	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7ab6-8ad0-17a7c16e130b	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2303	Buku & alat tulis	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7ae6-b20a-6a34dd963414	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2304	Seragam & sepatu	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7b34-abad-5fb03b436a1a	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2305	Les & ekstrakurikuler	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7b66-b425-cc618f9476c7	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2306	Uang saku & bekal	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7b95-a6f0-f86bfaf0919e	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2307	Antar jemput	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2308	Pengasuh & daycare	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2309	Popok & susu	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7c22-9958-f2c7183ddaa8	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2310	Kesehatan & imunisasi	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7c50-b101-f0b5b9692565	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2311	Pakaian	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7c98-abba-e54ebb62dec4	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2312	Mainan & hiburan	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7d4a-86b7-004dcd90d007	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2313	Ulang tahun & hadiah	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7d81-af26-06078deba503	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f840-7c18-9ffd-b0c4451a0993	01a2d150-f82a-7799-b6c7-502c01f96cd8	expense	5-2314	Kebutuhan lain	baby	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7dc2-ba6d-33f50b46b1f0	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f842-79a1-b729-6fcfa8962437	\N	expense	5-3001	Dokter & klinik	heart-pulse	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f842-79a1-b729-6fcfa8962437	\N	expense	5-3002	Obat & vitamin	heart-pulse	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7e20-94e5-738b479d9fc0	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f842-79a1-b729-6fcfa8962437	\N	expense	5-3003	Rawat inap	heart-pulse	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7e4f-87a7-b03cc522e789	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f842-79a1-b729-6fcfa8962437	\N	expense	5-3004	Gigi & mata	heart-pulse	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7e7e-99b1-ff0f7bf5c22c	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f842-79a1-b729-6fcfa8962437	\N	expense	5-3005	Laboratorium	heart-pulse	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7eac-90db-003df945efbf	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f842-79a1-b729-6fcfa8962437	\N	expense	5-3006	Iuran BPJS Kesehatan	heart-pulse	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7ecf-8252-cb92e1194095	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f843-7c8b-abfb-2db9b8a11915	\N	expense	5-3101	PBB	shield	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7ee8-9b90-94149cb85b4b	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f843-7c8b-abfb-2db9b8a11915	\N	expense	5-3102	Pajak kendaraan	shield	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7f01-a7f1-61b2505d866c	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f843-7c8b-abfb-2db9b8a11915	\N	expense	5-3103	Pajak penghasilan	shield	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7f19-9f02-6b864ccb7ab6	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f843-7c8b-abfb-2db9b8a11915	\N	expense	5-3104	Asuransi jiwa	shield	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f850-7f32-bdaf-f2b9c834df42	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f843-7c8b-abfb-2db9b8a11915	\N	expense	5-3105	Asuransi kesehatan	shield	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7014-8ba2-69f2e18ed8e3	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f843-7c8b-abfb-2db9b8a11915	\N	expense	5-3106	Asuransi kendaraan & rumah	shield	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f844-7bce-8440-6a9a7c9c423b	\N	expense	5-3201	Bantuan orang tua	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7056-a2c1-5f9b8a7cb2e3	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f844-7bce-8440-6a9a7c9c423b	\N	expense	5-3202	Bantuan keluarga lain	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-706f-a144-6e33a0a0a19c	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f844-7bce-8440-6a9a7c9c423b	\N	expense	5-3203	Zakat	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f844-7bce-8440-6a9a7c9c423b	\N	expense	5-3204	Infak & sedekah	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-70a1-a1b6-928996de5657	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f844-7bce-8440-6a9a7c9c423b	\N	expense	5-3205	Kado & kondangan	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-70be-87e4-9586dbc39278	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f844-7bce-8440-6a9a7c9c423b	\N	expense	5-3206	Kurban & hari raya	gift	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f846-74c4-9e2e-025859e51be5	\N	expense	5-3301	Rekreasi keluarga	gamepad-2	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-70ff-88ff-bd6ac2e45d62	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f846-74c4-9e2e-025859e51be5	\N	expense	5-3302	Liburan & hotel	gamepad-2	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7121-afca-37525fc5da91	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f846-74c4-9e2e-025859e51be5	\N	expense	5-3303	Mudik	gamepad-2	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7141-9536-5a2d4862add0	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f846-74c4-9e2e-025859e51be5	\N	expense	5-3304	Bioskop & acara	gamepad-2	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7166-9bbf-09db4bbe8f84	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f847-7b47-bd5d-eb43a554cf17	\N	expense	5-3401	Elektronik & gawai	shopping-bag	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7188-8391-b43e635bc912	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f847-7b47-bd5d-eb43a554cf17	\N	expense	5-3402	Belanja online	shopping-bag	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-71a6-a237-9556e4e5ae71	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f848-7edd-b9d0-ea02e500cf5b	\N	expense	5-3501	Makanan hewan	paw-print	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-71bf-9239-cb84e0e256ad	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f848-7edd-b9d0-ea02e500cf5b	\N	expense	5-3502	Dokter & vaksin hewan	paw-print	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-71d8-9a63-9a6dc66d30a8	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f848-7edd-b9d0-ea02e500cf5b	\N	expense	5-3503	Perlengkapan hewan	paw-print	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-71f1-8c8d-a7561eba3389	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f84a-7439-bfcc-35abeb200c8b	\N	expense	5-3601	Alat & perlengkapan kerja	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-720b-a5c9-3e413ee3587e	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f84a-7439-bfcc-35abeb200c8b	\N	expense	5-3602	Perjalanan kerja	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7224-ae86-eef1680577b4	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f84a-7439-bfcc-35abeb200c8b	\N	expense	5-3603	Pelatihan & sertifikasi	briefcase	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-723d-a9b3-40a71ae3f67e	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f84b-7585-9562-d29bf27ee687	\N	expense	5-3901	Administrasi & dokumen	ellipsis	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-7256-9480-bf8daa74a03f	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f84b-7585-9562-d29bf27ee687	\N	expense	5-3902	Denda	ellipsis	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-726d-90d5-3e05a3ecb4e0	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f84b-7585-9562-d29bf27ee687	\N	expense	5-3903	Kehilangan	ellipsis	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f851-728a-a568-78337509b6d2	01a2d150-f808-787c-a966-d28bd214f1dd	\N	01a2d150-f84b-7585-9562-d29bf27ee687	\N	expense	5-3904	Tidak terduga	ellipsis	\N	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f85a-7dca-8c70-ff5ff3f3aee4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	income	4-1700	Bunga piutang	percent	interest_income	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f85c-73eb-8fd4-defe4137813c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-4000	Bunga utang	percent	debt_interest	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f85d-7456-95ec-eb373dd21f29	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-4100	Biaya admin	receipt	admin_fee	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f85e-73a9-ac02-024f96212075	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	expense	5-4200	Bunga paylater & kartu kredit	credit-card	paylater_interest	\N	f	2027-01-01 19:54:34	2027-01-01 19:54:34
\.


--
-- Data for Name: credit_payments; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.credit_payments (id, household_id, created_by, private_to, account_id, from_account_id, transaction_id, date, principal, interest, note, created_at, updated_at) FROM stdin;
01a2d151-07f1-7def-a93f-6657e67434f7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-faea-77f7-a15a-17210cb000ae	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d151-067c-791a-8f66-a70bd0958b5b	2026-10-05	420000.00	12400.00	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0ad8-7035-a1ce-f0365af40909	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-faea-77f7-a15a-17210cb000ae	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d151-0962-752f-a46a-67f820848286	2026-12-05	300000.00	26550.00	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0c31-7591-8bb8-5ad127996e37	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	01a2d150-faea-77f7-a15a-17210cb000ae	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d151-0962-752f-a46a-67f820848286	2027-01-05	300000.00	26550.00	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: debt_payments; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.debt_payments (id, household_id, created_by, debt_id, account_id, date, principal, interest, created_at, updated_at) FROM stdin;
01a2d150-fc6d-77eb-a86a-f9cfb09ae3aa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-02-10	1440000.00	2210000.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc79-72f5-aad9-5d02b0b88f4d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-02-20	540949.00	109051.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc83-7b02-a41f-5217ade1492d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-02-12	300000.00	0.00	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fdbe-7dbe-900c-1cdaf526ab1e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-03-10	1450200.00	2199800.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdc8-7991-8106-8862873df5a1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-03-20	551873.00	98127.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdd1-7b70-9137-5f68595aa125	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-03-12	300000.00	0.00	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-ff2b-785a-a113-d42a20b74aa7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-04-10	1460472.00	2189528.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff34-7d74-8ab2-d9590b0425cd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-04-20	563018.00	86982.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff3d-7ebc-994d-39a1a72df821	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-04-12	300000.00	0.00	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d151-0094-7c04-af63-632ca6783e5c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-05-10	1470817.00	2179183.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-009e-7ce1-b796-276309409e5a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-05-20	574388.00	75612.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00a8-7256-8c94-d9b720480d72	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-05-12	300000.00	0.00	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-020c-7e1c-85e1-f9652e8bd74d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-06-10	1481236.00	2168764.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0216-7cfd-a87a-4decef33dc4d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-06-20	585988.00	64012.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0220-786a-9b6b-351749167275	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-06-12	300000.00	0.00	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-037c-74bc-af93-5be649b674df	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-07-10	1491728.00	2158272.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0386-705a-86f7-41d70d0664c6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-07-20	597821.00	52179.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0390-7c0c-a710-5a408598b4d1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-07-12	300000.00	0.00	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-04f6-7a18-99a9-0b218b86780c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-08-10	1502294.00	2147706.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0500-74ed-96a8-e340743cbd02	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-08-20	609894.00	40106.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-050a-7195-a55d-b133c0558c1b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-08-12	300000.00	0.00	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0665-72e1-adf9-75ca5f72996f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-09-10	1512935.00	2137065.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-066f-7039-8ce3-f1fd1d8c91f7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-09-20	622211.00	27789.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0677-734b-952d-4aa826c5abcd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-09-12	300000.00	0.00	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-07d5-7c87-b6bb-e38d1116ab3e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-10-10	1523652.00	2126348.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07de-7e24-a7e4-0d37beea77f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-10-20	634776.00	15224.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07e8-72bc-ae6e-7b3800d591c5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-10-12	300000.00	0.00	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0949-79c2-8b50-9c8f95396ead	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-11-10	1534444.00	2115556.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0953-7251-84ae-16c2d445c3f8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-11-20	119082.00	2405.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-095d-7276-aecc-5569e951fa2a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-11-12	300000.00	0.00	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0aca-7cac-a40d-2ca69179d161	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2026-12-10	1545313.00	2104687.00	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0c25-7cd9-9862-b1350d85cccc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-fae4-7960-9bd5-1a97af68047b	2027-01-01	1556259.00	2093741.00	2027-01-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: debts; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.debts (id, household_id, created_by, private_to, direction, name, counterparty, type, purpose, start_date, initial_balance, balance, apr, minimum_payment, due_day, tenor_months, account_id, note, created_at, updated_at) FROM stdin;
01a2d150-fb6f-7d95-8a42-fc0bbfad53d5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	payable	Cicilan laptop	Paylater contoh	paylater	consumptive	2026-02-01	5400000.00	0.00	24.000	650000.00	20	\N	\N	\N	2026-02-01 00:00:00	2026-11-30 00:00:00
01a2d150-fb71-795c-8fdd-d380b27925b9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	receivable	Pinjaman saudara	Saudara	personal	consumptive	2026-02-01	3000000.00	0.00	0.000	300000.00	\N	\N	\N	\N	2026-02-01 00:00:00	2026-11-30 00:00:00
01a2d150-fb6c-732b-a760-8f021e257460	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	payable	KPR rumah	Bank contoh	mortgage	consumptive	2026-02-01	312000000.00	294030650.00	8.500	3650000.00	10	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: default_role_permissions; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.default_role_permissions (role_key, permission, scope) FROM stdin;
owner	transactions.view	all
owner	transactions.create	all
owner	transactions.update	all
owner	transactions.delete	all
owner	accounts.view	all
owner	accounts.create	all
owner	accounts.update	all
owner	accounts.delete	all
owner	budgets.view	all
owner	budgets.create	all
owner	budgets.update	all
owner	budgets.delete	all
owner	debts.view	all
owner	debts.create	all
owner	debts.update	all
owner	debts.delete	all
owner	assets.view	all
owner	assets.create	all
owner	assets.update	all
owner	assets.delete	all
owner	goals.view	all
owner	goals.create	all
owner	goals.update	all
owner	goals.delete	all
owner	analysis.view	all
owner	data.export	all
owner	members.invite	all
owner	members.manage	all
owner	roles.manage	all
owner	children.view	all
owner	private.manage	all
owner	audit.view	all
owner	household.manage	all
owner	billing.manage	all
manager	transactions.view	all
manager	transactions.create	all
manager	transactions.update	all
manager	transactions.delete	all
manager	accounts.view	all
manager	accounts.create	all
manager	accounts.update	all
manager	accounts.delete	all
manager	budgets.view	all
manager	budgets.create	all
manager	budgets.update	all
manager	budgets.delete	all
manager	debts.view	all
manager	debts.create	all
manager	debts.update	all
manager	debts.delete	all
manager	assets.view	all
manager	assets.create	all
manager	assets.update	all
manager	assets.delete	all
manager	goals.view	all
manager	goals.create	all
manager	goals.update	all
manager	goals.delete	all
manager	analysis.view	all
manager	data.export	all
manager	members.invite	all
manager	children.view	all
manager	private.manage	all
manager	audit.view	all
member	transactions.view	all
member	accounts.view	all
member	budgets.view	all
member	debts.view	all
member	assets.view	all
member	goals.view	all
member	transactions.create	all
member	goals.create	all
member	analysis.view	all
member	private.manage	all
member	transactions.update	own
member	transactions.delete	own
member	goals.update	own
member	goals.delete	own
child	accounts.view	own
child	transactions.view	own
child	transactions.create	own
child	transactions.update	own
child	transactions.delete	own
child	goals.view	own
child	goals.create	own
child	goals.update	own
child	goals.delete	own
viewer	transactions.view	all
viewer	accounts.view	all
viewer	budgets.view	all
viewer	debts.view	all
viewer	assets.view	all
viewer	goals.view	all
viewer	analysis.view	all
\.


--
-- Data for Name: failed_jobs; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.failed_jobs (id, uuid, connection, queue, payload, exception, failed_at) FROM stdin;
\.


--
-- Data for Name: family_members; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.family_members (id, household_id, created_by, beneficiary_id, name, relation, birth_date, occupation, phone, note, created_at, updated_at) FROM stdin;
01a2d151-0c92-7808-ab34-3a59d35ccc39	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f826-7a97-a1aa-38612c3c7879	Bima Contoh	husband	1988-03-12	Karyawan	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c94-7c87-8e71-fccca6862562	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f827-7ea7-871b-059faa48d3c5	Rina Contoh	wife	1990-08-25	Wiraswasta	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c96-713b-a800-ab91a214ba42	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f829-7210-8f49-f8f2035f8390	Dito Contoh	child	2016-05-09	Sekolah dasar	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c97-74b8-bdee-2441d83f7132	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f82a-7799-b6c7-502c01f96cd8	Lala Contoh	child	2022-11-17	\N	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: financial_profiles; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.financial_profiles (id, household_id, created_by, private_to, birth_date, marital, dependants, income_type, retire_age, health, life_cover, no_debt, no_invest, inflation, return_before, return_after, years, spending_share, created_at, updated_at) FROM stdin;
01a2d151-0c99-7e93-baed-b5c13b61f5c0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	\N	\N	\N	fixed	56	bpjs	500000000.00	f	f	\N	\N	\N	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: goal_entries; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.goal_entries (id, household_id, created_by, goal_id, date, amount, note, created_at, updated_at) FROM stdin;
01a2d150-fb9f-7e18-93c9-36434b68d5c0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-02-01	24000000.00	Tabungan	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fca2-7e14-8918-78681f5b496d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-02-28	1000000.00	Tabungan	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fca4-755c-8d8d-99d026876e45	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-02-28	400000.00	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fe01-7c24-ad99-e8d581582201	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-03-31	1000000.00	Tabungan	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe03-722d-b99a-76724458eeee	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-03-31	400000.00	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-ff6f-752f-85b0-99f0f0993ea5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-04-30	1000000.00	Tabungan	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff70-7ac4-9e0d-1e7176c49966	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-04-30	400000.00	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d151-00df-7024-82a6-cec3cee15120	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-05-31	1000000.00	Tabungan	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00e0-755c-aa57-310880a90924	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-05-31	400000.00	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-024b-7d99-afc6-bcdd195c1c2e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-06-30	1000000.00	Tabungan	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-024d-7c20-948d-68ee4a450a25	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-06-30	400000.00	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-03c6-77db-942d-72c806f4b651	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-07-31	1000000.00	Tabungan	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03c7-7bd7-8a01-49cfd3a83959	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-07-31	400000.00	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0540-7cb0-829f-1055189bb748	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-08-31	1000000.00	Tabungan	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0542-73d2-92e5-0f99d874ea12	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-08-31	400000.00	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-06b2-7b1a-a0fb-2d936ae2b735	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-09-30	1000000.00	Tabungan	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06b4-73c6-bcb9-b6bf4d64fa04	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-09-30	400000.00	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-081f-7bc6-b249-e08ed1a24db4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-10-31	1000000.00	Tabungan	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0821-71f3-99a2-06883bd1b9d2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-10-31	400000.00	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0994-7c35-bea1-f3d974ca8953	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-11-30	1000000.00	Tabungan	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0996-7199-b247-41fa0fa21294	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-11-30	400000.00	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0b0d-71e3-9303-282e2e3b0dab	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2026-12-31	1000000.00	Tabungan	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b0e-7a45-8197-1064b871248c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2026-12-31	400000.00	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0c59-7d91-a9c1-42a138258b4f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9b-7995-ae82-bf1b0778e4bd	2027-01-01	1000000.00	Tabungan	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c5b-708f-99f5-e10c97bb3adb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb9e-72a3-8d19-c08127a1dea8	2027-01-01	400000.00	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0d0b-73ce-b66a-d758ebb65012	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d151-0d09-7c45-93b0-957c8a0aea3c	2027-01-01	900000.00	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d50-7a6a-99f6-4ab17bb3eb59	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d151-0d4f-717c-a5f5-43771ed72231	2027-01-01	420000.00	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
\.


--
-- Data for Name: goals; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.goals (id, household_id, created_by, private_to, type, name, target_amount, target_date, created_at, updated_at) FROM stdin;
01a2d150-fb9b-7995-ae82-bf1b0778e4bd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	emergency	Dana darurat	60000000.00	\N	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fb9e-72a3-8d19-c08127a1dea8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	saving	Liburan keluarga	12000000.00	2027-08-01	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d151-0d09-7c45-93b0-957c8a0aea3c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	saving	Tabungan kejutan	3000000.00	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d4f-717c-a5f5-43771ed72231	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	saving	Sepeda baru	1500000.00	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
\.


--
-- Data for Name: household_members; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.household_members (id, household_id, user_id, role_id, relationship, status, is_child, opening_date, created_at, updated_at) FROM stdin;
01a2d150-f81a-79b0-9bdb-689aa95e9d3f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f808-7f32-9839-4703312d09d4	husband	active	f	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f93b-7700-a81f-798309603e5a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f812-7a21-bed1-66c18d2c1d37	wife	active	f	\N	2027-01-01 19:54:35	2027-01-01 19:54:35
01a2d150-fa0b-780a-b70b-adbd1480eff0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	child	active	t	\N	2027-01-01 19:54:35	2027-01-01 19:54:35
01a2d150-fad9-764c-a36d-f85200e56032	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-facf-794f-a702-0b4af6bf1c54	01a2d150-f819-7334-a20e-97bf40cd839f	other	active	f	\N	2027-01-01 19:54:35	2027-01-01 19:54:35
\.


--
-- Data for Name: households; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.households (id, name, address, city, phone, opening_date, delete_at, created_at, updated_at) FROM stdin;
01a2d150-f808-787c-a966-d28bd214f1dd	Keluarga Contoh	Jalan Contoh No. 1	Kota Contoh	\N	\N	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
\.


--
-- Data for Name: investment_prices; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.investment_prices (id, household_id, created_by, investment_id, date, price) FROM stdin;
01a2d150-fb8a-714b-b378-fa10c3a0865f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-02-01	1980000.000000
01a2d150-fb97-77f3-a511-17cb2771ebca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7c-742d-be11-289d534c70a1	2026-02-01	15000000.000000
01a2d150-fc94-76b4-a34e-7699809107ee	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-02-06	1500.000000
01a2d150-fc9b-7a14-9972-39774927c423	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-02-28	1905000.000000
01a2d150-fdde-7ea7-be9c-99cab4c49b32	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-03-06	1504.500000
01a2d150-fdec-79df-b313-5597c219abc4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-03-09	2078000.000000
01a2d150-fdf5-7224-838a-dcc5cde20fbb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-03-31	1928500.000000
01a2d150-fdfd-7a20-9cf5-af521deab33d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-03-31	2005000.000000
01a2d150-ff4b-762d-96f2-0d44e83f7598	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-04-06	1543.500000
01a2d150-ff58-7106-8bbf-e6aadf5b7c3b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-04-12	2480000.000000
01a2d150-ff5f-742d-ae95-50b4927a1965	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-04-30	1952000.000000
01a2d150-ff65-725a-8915-ed13df76e8e1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-04-30	2214000.000000
01a2d150-ff6b-73a1-b6fe-9913637bdb7a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-04-30	2020000.000000
01a2d151-00b5-7902-978f-2bc41057183c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-05-06	1548.000000
01a2d151-00c1-7ac0-9090-1b483c68f63a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-05-14	4350.000000
01a2d151-00c8-74fd-a25c-ec327819a018	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-05-31	1975500.000000
01a2d151-00ce-7e04-a1f8-87632db7a5c4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-05-31	2206000.000000
01a2d151-00d5-7581-97a7-43d136b60b74	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-05-31	2035000.000000
01a2d151-00db-7def-b465-9099e74fe7e2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-05-31	4316.000000
01a2d151-022e-7493-9bc7-96fec3c7d6be	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-06-06	1534.500000
01a2d151-0234-7d91-b3e9-defa25ae77ef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-06-30	1999000.000000
01a2d151-023b-7b3f-af2d-28c9fcd53c5f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-06-30	2198000.000000
01a2d151-0241-7a1c-a62e-b14c7f6c4c72	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-06-30	2050000.000000
01a2d151-0248-7a41-a26b-6c5d72314ffd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-06-30	4333.000000
01a2d151-039f-781c-bd45-89edd4f6c475	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-07-06	1582.500000
01a2d151-03af-7e49-8bf5-e932c6f11bd4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-07-31	2022500.000000
01a2d151-03b6-76cc-9401-e59541d7ff52	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-07-31	2190000.000000
01a2d151-03bd-709b-8dcb-770765f6934e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-07-31	2065000.000000
01a2d151-03c3-77a9-934c-b6b6e9e39a44	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-07-31	4350.000000
01a2d151-0519-731a-8dec-0d6354f44728	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-08-06	1602.000000
01a2d151-0525-75a1-bce2-62782957c4eb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-08-14	3980.000000
01a2d151-052b-750e-b331-786d38ad9e1e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-08-31	2046000.000000
01a2d151-0531-76c0-a309-df3fa183a12c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-08-31	2182000.000000
01a2d151-0537-73d2-bc5a-a3115fd8e501	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-08-31	2080000.000000
01a2d151-053d-7d91-adf4-ed572fec6dd5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-08-31	4232.000000
01a2d151-0688-774f-b6f2-53d5fc1d7134	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-09-06	1585.500000
01a2d151-0699-7733-9522-4947f476c97e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-09-30	2069500.000000
01a2d151-06a0-73f7-beec-c3b8a39298f9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-09-30	2174000.000000
01a2d151-06a6-7fca-84c0-70a49c07e4ab	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-09-30	2095000.000000
01a2d151-06ae-7f16-965b-ba20459bc82e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-09-30	4249.000000
01a2d151-0801-7c87-a6c9-075ca1be887f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-10-06	1585.500000
01a2d151-0808-7a56-90be-a5a471d9cc04	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-10-31	2093000.000000
01a2d151-080f-75ae-b1e8-b9be2d99f3d4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-10-31	2166000.000000
01a2d151-0816-7028-ac89-a0625ea05e6f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-10-31	2110000.000000
01a2d151-081c-77ba-929f-23b24941a809	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-10-31	4266.000000
01a2d151-096e-72f9-ade8-544762304154	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-11-06	1620.000000
01a2d151-097e-71a9-abb2-1c39b9df810e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-11-30	2116500.000000
01a2d151-0984-79db-ac14-233595b819ac	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-11-30	2158000.000000
01a2d151-098b-745a-a031-3d10f4120569	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-11-30	2125000.000000
01a2d151-0991-7a10-be64-d88acf2ec137	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-11-30	4148.000000
01a2d151-0ae8-70b4-bcd0-209fdb191fb9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2026-12-06	1627.500000
01a2d151-0b09-7e35-a624-e5f890235245	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2026-12-31	4165.000000
01a2d151-0c3f-707e-94a5-c0ce3a14d722	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	2027-01-01	1656.000000
01a2d151-0c45-719d-aad1-8f1963261ed0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2027-01-01	2163500.000000
01a2d151-0c4a-7c6e-801a-4c65959f151c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2027-01-01	2142000.000000
01a2d151-0c50-7b8d-bde0-318672e80443	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2027-01-01	2155000.000000
01a2d151-0c56-7d70-a8cc-1c8cf3830db2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	2027-01-01	4182.000000
01a2d151-0af6-7420-8097-098b5d3c8ca9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	2026-12-31	2162700.000000
01a2d151-0afc-772f-ab56-35bf6600fd36	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	2026-12-31	2143000.000000
01a2d151-0b03-703d-bb2b-cfcec34e919f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	2026-12-31	2157000.000000
\.


--
-- Data for Name: investment_trades; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.investment_trades (id, household_id, created_by, investment_id, account_id, side, date, quantity, price, fee, realized_gain, reference, created_at, updated_at) FROM stdin;
01a2d150-fb7f-789b-a969-ac983ac1dfba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb76-79db-9b83-e28f01d3e279	\N	buy	2026-02-01	10.00000000	1980000.000000	0.00	0.00	CONTOH-001	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fb90-7991-9cfd-b7977f069e72	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7c-742d-be11-289d534c70a1	\N	buy	2026-02-01	1.00000000	15000000.000000	0.00	0.00	\N	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fc8c-71c2-bc7d-39fb32ca7d6a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-02-06	666.66670000	1500.000000	0.00	0.00	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fdd7-7b58-a68a-b7bccffb9b77	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-03-06	664.67260000	1504.500000	0.00	0.00	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fde3-75be-a33c-a30e75e1163c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-03-09	0.25000000	2078000.000000	0.00	0.00	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-ff44-714b-a68a-b43280cf0ad2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-04-06	647.87820000	1543.500000	0.00	0.00	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff4f-7a08-9a59-a75aef06d955	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-04-12	2.00000000	2480000.000000	0.00	0.00	CONTOH-002	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d151-00ad-7bb6-b051-406b207785b5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-05-06	645.99480000	1548.000000	0.00	0.00	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00ba-73f3-a573-de81453a6843	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-05-14	200.00000000	4350.000000	1500.00	0.00	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0226-7981-9497-c9669a1c1c39	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-06-06	651.67810000	1534.500000	0.00	0.00	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0397-798d-9460-e629c5b4647c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-07-06	631.91150000	1582.500000	0.00	0.00	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03a4-7824-a5c8-85c3e5a70fb6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-07-09	0.25000000	2150000.000000	0.00	0.00	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0510-7e4d-842f-e3c610e0afc5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-08-06	624.21970000	1602.000000	0.00	0.00	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-051e-72b8-becf-375ebce9e9bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-08-14	200.00000000	3980.000000	1500.00	0.00	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0680-78c8-9e25-9861c4e0fa81	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-09-06	630.71590000	1585.500000	0.00	0.00	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-068d-75f3-b5ec-0a195c181446	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb78-7093-b102-50bdaff31ca9	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-09-12	2.00000000	2210000.000000	0.00	0.00	CONTOH-003	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-07fa-7035-9733-ecfb3a407495	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-10-06	630.71590000	1585.500000	0.00	0.00	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0966-793f-a8e5-bb512294cbb2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-11-06	617.28400000	1620.000000	0.00	0.00	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0972-7bdb-9878-fafa3079f92d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb79-79db-a65c-317d25bc254e	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-11-09	0.25000000	2222000.000000	0.00	0.00	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0adf-7ba9-9eab-ca8f488cb74f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2026-12-06	614.43930000	1627.500000	0.00	0.00	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0aec-7153-96ab-83d2261e581e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	01a2d150-fae4-7960-9bd5-1a97af68047b	income	2026-12-20	0.00000000	0.000000	0.00	42000.00	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0c37-7aed-a57c-b10c55f7f22b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-fae4-7960-9bd5-1a97af68047b	buy	2027-01-01	603.86470000	1656.000000	0.00	0.00	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: investments; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.investments (id, household_id, created_by, private_to, type, brand, code, unit_weight, kind, name, platform, manager, quantity, avg_cost, current_price, priced_at, auto_price, store_price, price_source, annual_rate, tax_rate, maturity_date, rollover, note, created_at, updated_at) FROM stdin;
01a2d150-fb7c-742d-be11-289d534c70a1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	deposit	\N	\N	\N	\N	Deposito 12 bulan	Bank contoh	\N	1.00000000	15000000.000000	15000000.000000	2026-02-01	t	\N	\N	4.500	20.000	2027-02-01	principal	\N	2026-02-01 00:00:00	2026-02-01 00:00:00
01a2d150-fb73-7b02-8f23-0018d0d816db	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	mutual_fund	\N	\N	\N	index	Reksa dana indeks	Platform contoh	Manajer investasi contoh	7630.04140000	1572.730652	1656.000000	2027-01-01	t	\N	\N	\N	\N	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 00:00:00
01a2d150-fb7a-7f4f-8cff-6d5998cb7a6e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	stock	\N	CNTH	\N	\N	PT Contoh Tbk	Sekuritas contoh	\N	400.00000000	4172.500000	4182.000000	2027-01-01	f	\N	\N	\N	\N	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 00:00:00
01a2d150-fb76-79db-9b83-e28f01d3e279	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	gold	galeri24	\N	10.0000	\N	Emas Galeri 24 10 gram	Outlet Galeri 24	\N	10.00000000	1980000.000000	2163500.000000	2027-01-01	t	2251000.000000	Galeri 24	\N	\N	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 19:54:39
01a2d150-fb78-7093-b102-50bdaff31ca9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	gold	antam	\N	2.0000	\N	Emas Antam 2 gram	Pegadaian	\N	4.00000000	2345000.000000	2142000.000000	2027-01-01	t	2418000.000000	Galeri 24	\N	\N	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 19:54:39
01a2d150-fb79-79db-a65c-317d25bc254e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	gold	digital	\N	\N	\N	Tabungan Emas (Tring)	Tring	\N	0.75000000	2150000.000000	2155000.000000	2027-01-01	t	2224000.000000	Pegadaian	\N	\N	\N	\N	\N	2026-02-01 00:00:00	2027-01-01 19:54:39
\.


--
-- Data for Name: invitations; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.invitations (id, household_id, email, role_id, relationship, token_hash, expires_at, accepted_at, revoked_at, consent_at, invited_by, created_at, updated_at) FROM stdin;
01a2d150-f934-7ef1-bacb-8724e9b90b79	01a2d150-f808-787c-a966-d28bd214f1dd	istri@example.com	01a2d150-f812-7a21-bed1-66c18d2c1d37	wife	1417351ca2441c973d8c34d2022f44476afb991e089ddc8de371121deddc5217	2027-01-08 19:54:34	2027-01-01 19:54:35	\N	\N	01a2d150-f7fe-7543-8e39-ec86d3ac5817	2027-01-01 19:54:34	2027-01-01 19:54:35
01a2d150-fa08-7712-a997-ce4f7b21d33e	01a2d150-f808-787c-a966-d28bd214f1dd	anak@example.com	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	child	46714338cf9f286557b482c39db3b48002f11018ae63396c826b6e3bd5ace6fc	2027-01-08 19:54:34	2027-01-01 19:54:35	\N	2027-01-01 19:54:34	01a2d150-f7fe-7543-8e39-ec86d3ac5817	2027-01-01 19:54:34	2027-01-01 19:54:35
01a2d150-fad6-78b8-8cb9-b176d398c93d	01a2d150-f808-787c-a966-d28bd214f1dd	kakek@example.com	01a2d150-f819-7334-a20e-97bf40cd839f	other	530470df3a3854e3fef809c133b5a48e158995a38f11edda7036fe8bb7ea0b68	2027-01-08 19:54:34	2027-01-01 19:54:35	\N	\N	01a2d150-f7fe-7543-8e39-ec86d3ac5817	2027-01-01 19:54:34	2027-01-01 19:54:35
\.


--
-- Data for Name: job_batches; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.job_batches (id, name, total_jobs, pending_jobs, failed_jobs, failed_job_ids, options, cancelled_at, created_at, finished_at) FROM stdin;
\.


--
-- Data for Name: jobs; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.jobs (id, queue, payload, attempts, reserved_at, available_at, created_at) FROM stdin;
\.


--
-- Data for Name: ledger_accounts; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.ledger_accounts (id, household_id, created_by, private_to, code, name, type, section, parent_code, opening_balance, is_system, is_hidden, created_at, updated_at) FROM stdin;
01a2d150-faec-7014-b3d0-57a4292fa3dd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	1-1600	Uang jaminan sewa	asset	Aset lancar	\N	1500000.00	f	f	2026-02-01 00:00:00	2026-02-01 00:00:00
\.


--
-- Data for Name: market_prices; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.market_prices (id, kind, symbol, weight, price, store_price, source, date, created_at, updated_at) FROM stdin;
01a2d151-0c9c-7814-a56b-3794290e2e1f	gold	GALERI 24	1.0000	2167000.000000	2302000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0c9d-7c24-9692-1690837e76ab	gold	GALERI 24	2.0000	4325000.000000	4548000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0c9e-7cf9-b2bd-565051909fd9	gold	GALERI 24	5.0000	10813000.000000	11285000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0c9f-7d4f-a8f6-3d7b151cab59	gold	GALERI 24	10.0000	21627000.000000	22510000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca0-7da5-8be1-9426fb8dec69	gold	GALERI 24	25.0000	53801000.000000	55972000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca1-7fef-9cd6-a9fef7ffe740	gold	GALERI 24	50.0000	107602000.000000	111855000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca3-7051-8068-f2cd46f6c21b	gold	GALERI 24	100.0000	215205000.000000	223598000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca4-7106-af48-0e9053ea22ac	gold	ANTAM	2.0000	4286000.000000	4836000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca5-754b-b7da-2da2e1626c16	gold	ANTAM	3.0000	6430000.000000	7228000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca6-76fd-bdfa-af155502a0ab	gold	ANTAM	5.0000	10717000.000000	12013000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca7-7733-bad0-0d9cb35a2740	gold	ANTAM	10.0000	21434000.000000	23970000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca8-7706-b552-7fd9479c0673	gold	ANTAM	25.0000	53321000.000000	59796000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ca9-7733-8ee9-dfbd017266d1	gold	ANTAM	50.0000	106642000.000000	119512000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0caa-7866-9b47-33901d9fc077	gold	ANTAM	100.0000	213285000.000000	238944000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cab-7649-bb0d-bf50efc9af19	gold	ANTAM NON PEGADAIAN	1.0000	2041000.000000	2306000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cac-731a-9dbc-144cf59855b9	gold	ANTAM NON PEGADAIAN	2.0000	4083000.000000	4536000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cac-7f3f-9dbc-144cf5cca02d	gold	ANTAM NON PEGADAIAN	5.0000	10209000.000000	11263000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cad-7e5a-b7bc-99a6a406cba2	gold	ANTAM NON PEGADAIAN	10.0000	20418000.000000	22426000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cae-7ae9-baaf-0b1ee56faead	gold	ANTAM NON PEGADAIAN	25.0000	51047000.000000	55928000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0caf-7764-adb6-9dc2907d6f78	gold	ANTAM NON PEGADAIAN	50.0000	102094000.000000	111800000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb0-7381-a232-82f82ef64cdc	gold	ANTAM NON PEGADAIAN	100.0000	204189000.000000	223378000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb0-7f26-a232-82f82f5bccd4	gold	UBS	1.0000	2143000.000000	2324000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb1-7d8d-be73-926ba4c4f70d	gold	UBS	2.0000	4286000.000000	4612000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb2-7a0c-a443-39014f541bf5	gold	UBS	5.0000	10717000.000000	11395000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb3-7624-a78c-24ec7a799955	gold	UBS	10.0000	21434000.000000	22671000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb4-7220-ba21-0ab337d84489	gold	UBS	25.0000	53321000.000000	56566000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb4-7ddf-ba21-0ab3387e16b3	gold	UBS	50.0000	106642000.000000	112899000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb5-7be7-b97c-f5412e2b57c3	gold	UBS	100.0000	213285000.000000	225709000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb6-7916-b8a4-9e837e6e2cd1	gold	LOTUS ARCHI	1.0000	2143000.000000	2333000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb7-7570-a0b5-130375808ade	gold	LOTUS ARCHI	5.0000	10717000.000000	11437000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb8-7316-9305-689e72855dbc	gold	LOTUS ARCHI	10.0000	21434000.000000	22808000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb8-7f5c-9305-689e7288e407	gold	LOTUS ARCHI	25.0000	53321000.000000	56738000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cb9-7e4d-ac29-72a69bd4cceb	gold	LOTUS ARCHI	50.0000	106642000.000000	113345000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cba-7b60-860a-f6581d5e6fc4	gold	LOTUS ARCHI	100.0000	213285000.000000	226611000.000000	Galeri 24	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cbb-7845-bc32-0605114a5e0c	gold	PEGADAIAN DIGITAL	0.0100	21570.000000	22240.000000	Pegadaian	2026-12-31	2027-01-01 19:54:39	2027-01-01 19:54:39
\.


--
-- Data for Name: migrations; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.migrations (id, migration, batch) FROM stdin;
1	0001_01_01_000000_create_users_table	1
2	0001_01_01_000001_create_cache_table	1
3	0001_01_01_000002_create_jobs_table	1
4	2027_01_01_000000_create_household_tables	1
5	2027_01_01_000001_create_finance_tables	1
6	2027_01_01_000002_create_access_rules	1
\.


--
-- Data for Name: net_worth_snapshots; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.net_worth_snapshots (id, household_id, created_by, private_to, period, accounts, investments, assets, receivables, debts, net_worth, created_at, updated_at) FROM stdin;
01a2d150-fd01-7297-8017-bd2043f34742	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-01	59926499.95	35050000.05	753778248.76	2700000.00	316475051.00	534979697.76	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fe65-706e-ac2e-aba16d29c80d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-01	63566000.02	36789249.98	753104675.89	2400000.00	314425978.00	541433947.89	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-ffcc-7abc-bc2c-35ae6fc6c420	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-01	65413500.02	42507922.21	752449012.31	2100000.00	312279988.00	550190446.54	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d151-0141-74b0-aaf3-62006447dc77	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-01	68707500.07	44602778.64	751810511.80	1800000.00	310221283.00	556699507.51	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-02b1-7964-81e9-cacd5afca5a3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-01	72878000.03	45793488.32	751188459.22	1500000.00	308231059.00	563128888.57	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0429-7cb0-bcdc-84200bab645e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-01	76261500.08	47693179.01	750582169.25	1200000.00	306017010.00	569719838.34	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-05a1-7185-8e6d-02ae1b75f665	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-01	82553000.12	49818700.60	749990985.11	900000.00	303803822.00	579458863.83	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0717-7ed4-8ad8-e136e7e5b63c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-01	82242000.06	55325205.81	749414277.40	600000.00	302034176.00	585547307.27	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0884-70ed-acc3-6de68e4090a9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-01	86143600.00	56542505.87	748851442.92	300000.00	299229748.00	592607800.79	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0a03-7a24-b6d9-5f70064a91ac	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-01	90174612.92	58436964.59	748301903.63	0.00	298587222.00	598326259.14	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0b6f-7aa7-90f9-f66557cd891f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-01	96998562.96	59706102.58	747765105.56	0.00	296663909.00	607805862.10	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0c91-70fd-9fc4-c2fbe987f853	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	104506513.02	61127398.56	747240517.83	0.00	294722650.00	618151779.41	2027-01-01 00:00:00	2027-01-01 19:54:39
\.


--
-- Data for Name: password_reset_tokens; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.password_reset_tokens (email, token, created_at) FROM stdin;
\.


--
-- Data for Name: permissions; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.permissions (id, key, "position") FROM stdin;
01a2d150-f40c-722f-9b02-7cf6be4f5f6d	transactions.view	0
01a2d150-f40c-79a5-8480-4f706ef637aa	transactions.create	1
01a2d150-f40c-7ead-b435-cba9f429e827	transactions.update	2
01a2d150-f40d-753d-a201-3b461cfd61da	transactions.delete	3
01a2d150-f40d-7b95-bf75-70a3bd1ca039	accounts.view	4
01a2d150-f40e-7325-804c-2bb58ef65753	accounts.create	5
01a2d150-f40e-7876-8e77-691f5318de9a	accounts.update	6
01a2d150-f40f-7001-a23d-2a2d319844ae	accounts.delete	7
01a2d150-f40f-7611-97e6-3b9133343540	budgets.view	8
01a2d150-f40f-7a6a-b635-22ab900df316	budgets.create	9
01a2d150-f40f-7e92-9830-c9405160ac45	budgets.update	10
01a2d150-f410-7310-bccb-e270d59e06d0	budgets.delete	11
01a2d150-f410-76fd-ace8-240a56456a08	debts.view	12
01a2d150-f410-7bb4-a2c6-5186478f4daa	debts.create	13
01a2d150-f411-7054-a314-da17c5491dce	debts.update	14
01a2d150-f411-7588-bad9-8ae161a828d2	debts.delete	15
01a2d150-f411-7a89-8028-e0526494698a	assets.view	16
01a2d150-f411-7fc4-9cd9-569706850f75	assets.create	17
01a2d150-f412-741f-9c4f-0ac30cef32d4	assets.update	18
01a2d150-f412-78c9-abeb-737524be87c5	assets.delete	19
01a2d150-f412-7d2f-8953-e08e29c6e453	goals.view	20
01a2d150-f413-74a5-bb7a-6eabeaba3541	goals.create	21
01a2d150-f413-7ab9-b403-7817754aa6e8	goals.update	22
01a2d150-f414-70ec-b18c-86199cfc242b	goals.delete	23
01a2d150-f414-7718-967a-ddfc04d96515	analysis.view	24
01a2d150-f414-7c6f-97e7-7ce13531c5de	data.export	25
01a2d150-f415-72b4-82ba-15552f8804fc	members.invite	26
01a2d150-f415-7912-9ed7-5591e3a471b8	members.manage	27
01a2d150-f415-7ff1-a146-545a464f21a6	roles.manage	28
01a2d150-f416-7549-8485-fa68df93dd6f	children.view	29
01a2d150-f416-7a3b-85ae-8977aae1f278	private.manage	30
01a2d150-f416-7f4e-8bde-e8af2ad1eeb0	audit.view	31
01a2d150-f417-74ce-b5c2-6511d0fd7159	household.manage	32
01a2d150-f417-795d-92d7-41a5676ce2cb	billing.manage	33
\.


--
-- Data for Name: plan_checks; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.plan_checks (id, household_id, created_by, private_to, key, done_by, done_at) FROM stdin;
\.


--
-- Data for Name: profiles; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.profiles (id, full_name, nickname, avatar_url, created_at, updated_at) FROM stdin;
01a2d150-f7fe-7543-8e39-ec86d3ac5817	Bima Contoh	Bima	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f926-7a7a-bb9d-d1b560484471	Rina Contoh	Rina	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-fa00-732f-9d7b-45c8d7795f1a	\N	Dito	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-facf-794f-a702-0b4af6bf1c54	Kakek Contoh	\N	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
\.


--
-- Data for Name: recurring_transactions; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.recurring_transactions (id, household_id, created_by, private_to, type, account_id, to_account_id, category_id, beneficiary_id, amount, description, frequency, start_date, next_date, end_date, runs, is_active, created_at, updated_at) FROM stdin;
01a2d150-fafb-7e6e-b8da-5ca451343bc0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	monthly	2026-02-03	2027-01-03	\N	11	t	2026-02-01 00:00:00	2026-12-31 00:00:00
01a2d150-fafd-77d2-94e4-375b54045aa6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	monthly	2026-02-04	2027-01-04	\N	11	t	2026-02-01 00:00:00	2026-12-31 00:00:00
01a2d150-faf8-7bce-942b-b6a337f63c5a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	monthly	2026-02-05	2027-01-05	\N	11	t	2026-02-01 00:00:00	2026-12-31 00:00:00
01a2d150-fafa-73ba-843f-796008ff333c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	monthly	2026-02-08	2027-01-08	\N	11	t	2026-02-01 00:00:00	2026-12-31 00:00:00
01a2d150-faf5-7610-864c-d50a9712702f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	monthly	2026-02-01	2027-02-01	\N	12	t	2026-02-01 00:00:00	2027-01-01 00:00:00
\.


--
-- Data for Name: role_permissions; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.role_permissions (id, household_id, role_id, permission_id, scope) FROM stdin;
01a2d150-f80d-72e7-9351-d76a9e972439	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40e-7325-804c-2bb58ef65753	all
01a2d150-f80d-7987-8dd6-e1e8a946a381	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40f-7001-a23d-2a2d319844ae	all
01a2d150-f80d-79ee-8e71-4fb6ffe53c78	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40e-7876-8e77-691f5318de9a	all
01a2d150-f80d-7a09-b7f6-c4061206cbb8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40d-7b95-bf75-70a3bd1ca039	all
01a2d150-f80d-7a1d-b21f-bebb88ea9026	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f414-7718-967a-ddfc04d96515	all
01a2d150-f80d-7a30-b201-4b4705ed5a2d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f411-7fc4-9cd9-569706850f75	all
01a2d150-f80d-7a41-9b58-88e9db4dfd56	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f412-78c9-abeb-737524be87c5	all
01a2d150-f80d-7a52-8673-a83ef925e7e3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f412-741f-9c4f-0ac30cef32d4	all
01a2d150-f80d-7a63-8ba6-bd9669f387bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f411-7a89-8028-e0526494698a	all
01a2d150-f80d-7a76-acff-68481d684d80	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f416-7f4e-8bde-e8af2ad1eeb0	all
01a2d150-f80d-7a89-9a13-eb61d84731ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f417-795d-92d7-41a5676ce2cb	all
01a2d150-f80d-7a9a-a2b2-a504e44f58cf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40f-7a6a-b635-22ab900df316	all
01a2d150-f80d-7aab-8232-255bd7731f86	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f410-7310-bccb-e270d59e06d0	all
01a2d150-f80d-7abc-8e1c-4116aef2e641	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40f-7e92-9830-c9405160ac45	all
01a2d150-f80d-7ace-a198-0a041509358e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40f-7611-97e6-3b9133343540	all
01a2d150-f80d-7adf-9199-e838d1cb57f6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f416-7549-8485-fa68df93dd6f	all
01a2d150-f80d-7af1-b519-0976f3b710f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f414-7c6f-97e7-7ce13531c5de	all
01a2d150-f80d-7b09-bb6e-d9bc7d34e993	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f410-7bb4-a2c6-5186478f4daa	all
01a2d150-f80d-7b1c-94f6-c62b50761de0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f411-7588-bad9-8ae161a828d2	all
01a2d150-f80d-7b2e-b4b8-1836db74b63c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f411-7054-a314-da17c5491dce	all
01a2d150-f80d-7b41-8660-114c84f61229	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f410-76fd-ace8-240a56456a08	all
01a2d150-f80d-7b53-be20-07bb5b9f9fed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f413-74a5-bb7a-6eabeaba3541	all
01a2d150-f80d-7b64-9eea-8a15b09b0e62	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f414-70ec-b18c-86199cfc242b	all
01a2d150-f80d-7b75-ba3e-61308038001e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f413-7ab9-b403-7817754aa6e8	all
01a2d150-f80d-7b87-8c86-eeb38db011ff	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f412-7d2f-8953-e08e29c6e453	all
01a2d150-f80d-7b98-aca6-2bc66969c870	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f417-74ce-b5c2-6511d0fd7159	all
01a2d150-f80d-7baa-a040-91b4480d2b26	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f415-72b4-82ba-15552f8804fc	all
01a2d150-f80d-7bbc-ad55-3d722c8112ee	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f415-7912-9ed7-5591e3a471b8	all
01a2d150-f80d-7bcd-a40a-d1162613df9f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f416-7a3b-85ae-8977aae1f278	all
01a2d150-f80d-7bde-adb6-4c4c6932a422	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f415-7ff1-a146-545a464f21a6	all
01a2d150-f80d-7bf1-afd4-3de36834373d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40c-79a5-8480-4f706ef637aa	all
01a2d150-f80d-7c03-8b35-7fefbd4b5dbc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40d-753d-a201-3b461cfd61da	all
01a2d150-f80d-7c15-b8a1-62f9d7589f8e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40c-7ead-b435-cba9f429e827	all
01a2d150-f80d-7c27-99af-97a1d4891854	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f40c-722f-9b02-7cf6be4f5f6d	all
01a2d150-f813-71c0-a2d0-0b9880d2f5b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40e-7325-804c-2bb58ef65753	all
01a2d150-f813-725a-a086-0ef78af364bb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40f-7001-a23d-2a2d319844ae	all
01a2d150-f813-7277-891e-efcf34f9d0f3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40e-7876-8e77-691f5318de9a	all
01a2d150-f813-728e-84fb-7dceecf25f4f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40d-7b95-bf75-70a3bd1ca039	all
01a2d150-f813-72a4-85a7-8bf82d9707f8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f414-7718-967a-ddfc04d96515	all
01a2d150-f813-72b8-ae61-4973981cddb8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f411-7fc4-9cd9-569706850f75	all
01a2d150-f813-72ca-9ac6-53e16e3b0414	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f412-78c9-abeb-737524be87c5	all
01a2d150-f813-72dd-b324-f0bc05400d77	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f412-741f-9c4f-0ac30cef32d4	all
01a2d150-f813-72f0-ae41-049b17a2b097	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f411-7a89-8028-e0526494698a	all
01a2d150-f813-7303-ba92-53ebf38f49b5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f416-7f4e-8bde-e8af2ad1eeb0	all
01a2d150-f813-7317-a3dd-d444487bb430	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40f-7a6a-b635-22ab900df316	all
01a2d150-f813-7329-a6bc-f7292d233e01	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f410-7310-bccb-e270d59e06d0	all
01a2d150-f813-733b-a673-eb155c80356c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40f-7e92-9830-c9405160ac45	all
01a2d150-f813-734e-8591-82d4919a6b7a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40f-7611-97e6-3b9133343540	all
01a2d150-f813-7360-a493-c031e1ee144a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f416-7549-8485-fa68df93dd6f	all
01a2d150-f813-7372-ac7b-37c91f3af941	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f414-7c6f-97e7-7ce13531c5de	all
01a2d150-f813-7385-8add-1e9700fe68fb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f410-7bb4-a2c6-5186478f4daa	all
01a2d150-f813-7397-984c-24f0d19050ce	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f411-7588-bad9-8ae161a828d2	all
01a2d150-f813-73aa-9f49-df5542d83508	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f411-7054-a314-da17c5491dce	all
01a2d150-f813-73bc-8531-21f13cd576ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f410-76fd-ace8-240a56456a08	all
01a2d150-f813-73ce-a0fa-569547907e4f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f413-74a5-bb7a-6eabeaba3541	all
01a2d150-f813-73e0-bfc3-21ef8aa63227	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f414-70ec-b18c-86199cfc242b	all
01a2d150-f813-73f3-a2b3-2bc9b2bb4f64	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f413-7ab9-b403-7817754aa6e8	all
01a2d150-f813-7405-9c84-927074e173e6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f412-7d2f-8953-e08e29c6e453	all
01a2d150-f813-7417-a030-eb91354281f9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f415-72b4-82ba-15552f8804fc	all
01a2d150-f813-7429-8e14-b010c17e831d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f416-7a3b-85ae-8977aae1f278	all
01a2d150-f813-743c-9414-e0a63b519f9b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40c-79a5-8480-4f706ef637aa	all
01a2d150-f813-744f-9254-50ae9547db6b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40d-753d-a201-3b461cfd61da	all
01a2d150-f813-7461-a336-3ec8efa79f42	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40c-7ead-b435-cba9f429e827	all
01a2d150-f813-7473-a953-32eb7fee1c39	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f40c-722f-9b02-7cf6be4f5f6d	all
01a2d150-f816-763c-a7d1-a32267b7758f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f40d-7b95-bf75-70a3bd1ca039	all
01a2d150-f816-76ba-a65a-ec5815ea014b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f414-7718-967a-ddfc04d96515	all
01a2d150-f816-76d6-a802-f3e93f7e9a0e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f411-7a89-8028-e0526494698a	all
01a2d150-f816-76ed-aa08-df4796b6fca1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f40f-7611-97e6-3b9133343540	all
01a2d150-f816-7700-ad08-55758e680290	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f410-76fd-ace8-240a56456a08	all
01a2d150-f816-7714-9422-c4a7c6284040	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f413-74a5-bb7a-6eabeaba3541	all
01a2d150-f816-7727-8944-a618183cc97d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f414-70ec-b18c-86199cfc242b	own
01a2d150-f816-773a-8fdf-3367a9238133	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f413-7ab9-b403-7817754aa6e8	own
01a2d150-f816-774d-829a-c5b0fb9e376c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f412-7d2f-8953-e08e29c6e453	all
01a2d150-f816-7760-9a70-8a1f216117ff	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f416-7a3b-85ae-8977aae1f278	all
01a2d150-f816-7780-ade5-55427c97155e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f40c-79a5-8480-4f706ef637aa	all
01a2d150-f816-7793-88fb-cf7189775ddf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f40d-753d-a201-3b461cfd61da	own
01a2d150-f816-77a5-a395-14d00afb9610	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f40c-7ead-b435-cba9f429e827	own
01a2d150-f816-77b8-a4cd-9993ff62dd74	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f40c-722f-9b02-7cf6be4f5f6d	all
01a2d150-f818-72df-94a3-23586d0e188a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f40d-7b95-bf75-70a3bd1ca039	own
01a2d150-f818-7354-878d-fb5eec1230bd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f413-74a5-bb7a-6eabeaba3541	own
01a2d150-f818-736e-ba5b-62ac895d5292	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f414-70ec-b18c-86199cfc242b	own
01a2d150-f818-7383-92fd-4305f1814bf2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f413-7ab9-b403-7817754aa6e8	own
01a2d150-f818-748a-9e16-43141122a978	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f412-7d2f-8953-e08e29c6e453	own
01a2d150-f818-74a1-9618-ca915c57dc9a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f40c-79a5-8480-4f706ef637aa	own
01a2d150-f818-74b4-914c-4cff4cbe211c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f40d-753d-a201-3b461cfd61da	own
01a2d150-f818-74c7-b725-68c5e192c0f8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f40c-7ead-b435-cba9f429e827	own
01a2d150-f818-74da-b378-503b642ea2c6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f40c-722f-9b02-7cf6be4f5f6d	own
01a2d150-f819-787e-aabd-15cadeba5e9b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f819-7334-a20e-97bf40cd839f	01a2d150-f40d-7b95-bf75-70a3bd1ca039	all
01a2d150-f819-78e6-ae8a-86c10ba6d995	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f819-7334-a20e-97bf40cd839f	01a2d150-f414-7718-967a-ddfc04d96515	all
01a2d150-f819-7900-8c79-8bcc8e567889	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f819-7334-a20e-97bf40cd839f	01a2d150-f411-7a89-8028-e0526494698a	all
01a2d150-f819-7920-ab72-7f3d6c4e4ce0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f819-7334-a20e-97bf40cd839f	01a2d150-f40f-7611-97e6-3b9133343540	all
01a2d150-f819-7933-baad-94780a5d92c5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f819-7334-a20e-97bf40cd839f	01a2d150-f410-76fd-ace8-240a56456a08	all
01a2d150-f819-7945-9617-d991db0879f8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f819-7334-a20e-97bf40cd839f	01a2d150-f412-7d2f-8953-e08e29c6e453	all
01a2d150-f819-7958-812f-3d2e84ad742f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f819-7334-a20e-97bf40cd839f	01a2d150-f40c-722f-9b02-7cf6be4f5f6d	all
\.


--
-- Data for Name: roles; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.roles (id, household_id, key, name, is_system, created_at, updated_at) FROM stdin;
01a2d150-f808-7f32-9839-4703312d09d4	01a2d150-f808-787c-a966-d28bd214f1dd	owner	Pemilik	t	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f812-7a21-bed1-66c18d2c1d37	01a2d150-f808-787c-a966-d28bd214f1dd	manager	Pengelola	t	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f815-7f44-be23-2e4643045d63	01a2d150-f808-787c-a966-d28bd214f1dd	member	Anggota	t	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f817-7ccd-bcdc-7d6556d4ede0	01a2d150-f808-787c-a966-d28bd214f1dd	child	Anak	t	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f819-7334-a20e-97bf40cd839f	01a2d150-f808-787c-a966-d28bd214f1dd	viewer	Pengamat	t	2027-01-01 19:54:34	2027-01-01 19:54:34
\.


--
-- Data for Name: sessions; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.sessions (id, user_id, ip_address, user_agent, payload, last_activity) FROM stdin;
\.


--
-- Data for Name: transactions; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.transactions (id, household_id, created_by, private_to, date, type, account_id, to_account_id, category_id, beneficiary_id, amount, description, source_type, source_id, created_at, updated_at) FROM stdin;
01a2d150-fba4-7093-8ebd-6ee006865d77	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbaa-70e9-baa3-53c5a7b3f9f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d150-fba4-7093-8ebd-6ee006865d77	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbad-786a-bfa8-ba4350e2be1b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbb1-77ce-b94d-dc8ee3c4de7b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d150-fbad-786a-bfa8-ba4350e2be1b	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbb4-733b-a3a7-44cf344ca218	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbb7-7ef1-8ae6-178e54e01e74	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbbb-782d-b5d4-40b21ec107f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbbe-7926-aa28-b31b916c1664	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-20	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	100500.00	Sayur dan buah	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbc3-7f06-93f9-f64e9cf85c24	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-23	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	87000.00	Pasar	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbc9-72bc-907b-244f16ae9f47	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-28	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	140500.00	Sayur dan buah	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbce-7256-9dea-d2791207d81a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-18	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	82000.00	Sayur dan buah	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbd2-7c8f-81ad-c0e8665324e8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-17	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	117000.00	Ikan dan ayam	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbd7-7a97-a33e-54d92b987130	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-23	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	96500.00	Sayur dan buah	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbdc-7989-9c11-4e85f196dd40	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-24	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	338500.00	Beras dan minyak	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbe1-7c1c-847c-ce56dc80eff3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-25	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	191500.00	Belanja mingguan	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbe6-7b3f-be18-bc05cc37b556	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-25	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	22000.00	Sarapan	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbeb-7428-a733-4d6a9a0918e6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	30000.00	Makan siang	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbee-7200-9d3c-7c628650e2e6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-16	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	31500.00	Makan siang	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbf1-705e-a9b6-2379a19fe983	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-20	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	44500.00	Makan siang	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbf3-7e9b-a22d-dc3177f632a0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-25	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	29000.00	Sarapan	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbf6-7b4b-923f-e447acc0eeb4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-25	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	31500.00	Sarapan	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbf9-7800-8d1f-031773b756f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	20000.00	Kopi	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbfc-75d7-964c-341526a23a7b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-06	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	29000.00	Kopi	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fbff-76bc-812c-7e4267569540	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-05	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	20500.00	Camilan	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc03-7066-acca-ba60b6e9b3a1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-04	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	147500.00	Makan bersama keluarga	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc06-7347-9d81-c16945d28720	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-21	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	256000.00	Makan bersama keluarga	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc08-7d81-b6bb-8f0c63a312dd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-06	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	56000.00	Bensin	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc0b-74ac-9839-070517140048	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-07	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	35500.00	Bensin	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc0d-7deb-9587-47b2419f6f85	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-25	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	34500.00	Bensin	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc10-77b6-80f6-93288e1fc3f7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-12	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	54500.00	Bensin	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc13-7662-9b4d-ff131039f8d7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-14	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	9500.00	Parkir	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc16-72ac-9492-9e7bf2711113	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-10	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	4500.00	Tol	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc18-7d37-8b4e-b324604c91dc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-09	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	9000.00	Parkir	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc1b-7d78-b682-4a2b27d1eb49	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-14	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	22500.00	Bekal	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc21-7ad9-b5d2-cabebf040c6d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-02	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	40000.00	Bekal	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc27-75db-a890-b8e537221c49	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-20	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	31500.00	Bekal	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc2c-7bae-8dba-59e292aa68f5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-08	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	23500.00	Bekal	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc32-72ac-86b9-4763333093aa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-22	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc38-70c8-8534-69d96b9feedd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-02	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	194000.00	Susu	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc3e-7b1e-9099-8205e2f0fcf2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-10	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	195000.00	Susu	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc44-7ed9-96fd-f036bf6185cb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-24	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	152500.00	Perawatan diri	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc4b-77ef-a5b5-aababf8da251	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	86500.00	Buku	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc51-7e00-ba89-ba886bb2799f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-02-12	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	172000.00	Apotek	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc59-7b74-bc53-a1e878ec3aa5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-15	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	164500.00	Bioskop	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc60-7066-96f6-f0c99fac1695	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-13	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc64-7493-92a9-9c9f5e20c1b3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-22	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	66500.00	Infak	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc67-77a5-835e-8212e7e7abd4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-12	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	49000.00	Infak	\N	\N	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc70-78e1-bf03-8660465c7a8f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1440000.00	Pokok: KPR rumah	debt_payment	01a2d150-fc6d-77eb-a86a-f9cfb09ae3aa	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc73-7410-bb54-cd65872c2f8c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2210000.00	Bunga: KPR rumah	debt_payment	01a2d150-fc6d-77eb-a86a-f9cfb09ae3aa	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc7a-7e08-9a98-d551feab5108	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	540949.00	Pokok: Cicilan laptop	debt_payment	01a2d150-fc79-72f5-aad9-5d02b0b88f4d	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc7d-7706-b0fb-7eb502afb699	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	109051.00	Bunga: Cicilan laptop	debt_payment	01a2d150-fc79-72f5-aad9-5d02b0b88f4d	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc85-7947-a4dd-41c298d80713	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d150-fc83-7b02-a41f-5217ade1492d	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fc91-792b-b8cd-a8019c952767	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1000000.05	Beli Reksa dana indeks	investment_trade	01a2d150-fc8c-71c2-bc7d-39fb32ca7d6a	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcb8-7da5-8146-db830ddbcb89	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcc3-7414-8bc6-286911b73d78	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fccc-7c20-ac33-5433258d17ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fcd6-7624-900f-1c9d93de0abb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fce0-74d9-b5ea-f954b2ff962b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-02-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-02-28 00:00:00	2026-02-28 00:00:00
01a2d150-fd03-7814-be6f-a8a52ab90978	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd07-7b0a-ba74-03f30f98729d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d150-fd03-7814-be6f-a8a52ab90978	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd0a-77ef-8338-311de2dbf7f5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd0e-75b6-b078-cfc235481961	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d150-fd0a-77ef-8338-311de2dbf7f5	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd10-7d0a-bb5c-94adb1b2af01	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd14-79c2-bd80-402aa7b3c79d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd18-76f5-a5a4-62f1dc857872	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd1b-7c3d-9f8d-e4ad604abbba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-17	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	152000.00	Sayur dan buah	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd21-74d9-a40d-b0f62b081f9b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-28	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	129000.00	Pasar	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd26-7a04-a67c-829646ec7cd6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-05	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	132500.00	Ikan dan ayam	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd2b-7def-acc3-32ffdb3fac18	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-21	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	72500.00	Pasar	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd31-7462-a21a-829c269a506b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-19	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	151000.00	Pasar	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd36-7a2d-9ab0-ecf2171c4824	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-08	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	106000.00	Sayur dan buah	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd3b-7c49-8688-9caa758a62a1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-04	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	192500.00	Belanja mingguan	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd40-7e49-b574-9d19d78cc221	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-21	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	283000.00	Belanja mingguan	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd46-70d0-9d89-7785e6c016ba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-18	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	29500.00	Makan siang	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd4a-7851-8946-2c358c252cb7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-15	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	39500.00	Makan siang	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd4d-733f-8af1-5e88f29dd69a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-26	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	30500.00	Sarapan	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd4f-7e39-b300-34c49be7d230	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-08	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	30000.00	Makan siang	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd52-7f06-bcc6-2f5b472ddaf9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-12	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	37500.00	Makan siang	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd55-7aac-bb03-5818e38ad397	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	22500.00	Sarapan	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd58-76c0-a509-dd925dd36a79	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-14	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	34000.00	Kopi	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd5f-7974-add7-62de6ec330f1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-17	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	29000.00	Kopi	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd62-772b-a30a-edced749cb74	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	26500.00	Kopi	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd65-7181-919b-d3c0e957a1a7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-17	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	289000.00	Makan bersama keluarga	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd67-7db6-8c3f-c79ba7598820	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-27	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	216000.00	Makan bersama keluarga	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd6a-7ab0-a971-69af4a073f28	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-22	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	26500.00	Bensin	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd6d-75ef-987d-6ec3d5cd3335	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-03	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	32500.00	Bensin	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd70-71a9-8d65-e5c3738b085b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-12	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	54000.00	Bensin	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd72-7e39-b683-3fbef6f99751	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-13	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	25500.00	Bensin	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd75-7a10-b762-464cc708beba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	11000.00	Tol	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd78-7620-82ea-805b482236a9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-18	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	10000.00	Tol	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd7b-728b-ae4a-1ebd58b8a6ad	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-14	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	7500.00	Tol	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd7e-74e9-bfee-791a084e679a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-17	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	25500.00	Bekal	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd83-7a04-9a67-36e44a3c0e32	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-15	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	21500.00	Bekal	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd88-7c0c-8b76-37d43163dbf2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-06	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	37000.00	Uang saku	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd8e-71a5-afc8-343a1a76d203	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-28	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	48000.00	Uang saku	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd93-738d-bba4-056d31b78f1d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-20	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd98-7631-a091-aa418a3bf327	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-06	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	186500.00	Popok	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fd9d-7c39-a89b-27154e3782a2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-26	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	138000.00	Susu	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fda2-7c8f-8bb8-e988f4ca5dae	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-14	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	198000.00	Perawatan diri	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fda7-7526-84a5-900f21e4fa9c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-19	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	103000.00	Buku	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdab-7bba-8d3a-92668c164360	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-03-20	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	93500.00	Apotek	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdb0-72c8-b84f-9242acfbba7f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	191000.00	Tiket wisata	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdb4-742d-9939-b92c9eac91b2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-28	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdb6-7c76-b770-745e71083a3f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-10	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	88500.00	Infak	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdb9-7a14-8c38-539f3155f541	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-02	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	30500.00	Infak	\N	\N	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdc0-7ad9-817f-30542a85580c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1450200.00	Pokok: KPR rumah	debt_payment	01a2d150-fdbe-7dbe-900c-1cdaf526ab1e	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdc3-74b4-93c6-b15f21d0f41c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2199800.00	Bunga: KPR rumah	debt_payment	01a2d150-fdbe-7dbe-900c-1cdaf526ab1e	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdca-7435-ad79-637cbdd2b79b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	551873.00	Pokok: Cicilan laptop	debt_payment	01a2d150-fdc8-7991-8106-8862873df5a1	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdcc-78c8-bd4c-bf4bdf9f64dd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	98127.00	Bunga: Cicilan laptop	debt_payment	01a2d150-fdc8-7991-8106-8862873df5a1	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fdd3-7493-a7d0-50d33ead23af	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d150-fdd1-7b70-9137-5f68595aa125	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fddc-75d7-a79e-6182f2448ebd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	999999.93	Beli Reksa dana indeks	investment_trade	01a2d150-fdd7-7b58-a68a-b7bccffb9b77	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fde8-7795-9b4a-3a1086784045	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-09	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	519500.00	Beli Tabungan Emas (Tring)	investment_trade	01a2d150-fde3-75be-a33c-a30e75e1163c	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe11-7af1-b7f8-4e8d8037b8b5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe1b-7893-9484-54dc1c671608	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe26-72b0-8534-e602135a1fd3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe30-729b-afc8-4c12e0af0747	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe3a-7245-8779-d07dff12bbeb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-03-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-03-31 00:00:00	2026-03-31 00:00:00
01a2d150-fe67-794b-9f17-040341bb6e6d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe6b-7dae-b512-4ba319927b11	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d150-fe67-794b-9f17-040341bb6e6d	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe6e-7c1c-bf16-4b8cc378cd96	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe72-765a-a0d5-e22b6953b94b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d150-fe6e-7c1c-bf16-4b8cc378cd96	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe74-7e10-9f04-6b8012584469	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe78-7ce5-a621-99bf115c6707	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe7c-7c62-9797-a58cb84f180f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe80-705a-8cbd-b6b93e4762d7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-24	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	125000.00	Sayur dan buah	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe85-7991-9704-1ad86743d62e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-10	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	58500.00	Ikan dan ayam	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe8b-7326-8196-81e95c0b495d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-11	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	56500.00	Pasar	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe90-7974-a864-78f28903d917	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-20	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	137000.00	Sayur dan buah	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe96-714f-91c4-be94792bb1ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-18	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	82000.00	Ikan dan ayam	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fe9b-73fb-8c88-450289d9c881	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-02	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	136500.00	Pasar	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fea0-775c-a134-9ce4120b11b5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-08	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	201000.00	Beras dan minyak	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fea5-7beb-96f3-fa9a5715fefc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-05	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	264500.00	Belanja mingguan	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-feaa-7c7a-a54c-55f844329297	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	37500.00	Sarapan	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-feaf-773b-9a76-e4d78654c95f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-16	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	20000.00	Makan siang	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-feb2-73a9-9d06-bfa32592f4cb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-05	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	19500.00	Makan siang	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-feb4-7e97-adb7-44fb32970141	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-07	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	34000.00	Makan siang	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-feb7-7c08-91d0-75fd9ca62da5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-15	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	31500.00	Makan siang	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-feba-77ce-a92c-13e422cacddf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-13	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	44500.00	Sarapan	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-febd-76c0-abe5-5ceb0a349796	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	25500.00	Kopi	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fec0-778d-a141-24068dd76bc3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-19	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	19000.00	Kopi	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fec3-7e3d-a8ac-d51c18767366	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	35000.00	Camilan	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fec7-7208-84c0-d5e6478d36a8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-06	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	223000.00	Makan bersama keluarga	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-feca-7218-b648-b1e181a8f353	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-23	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	215000.00	Makan bersama keluarga	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fecd-73a5-b064-6891f5f450a5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-17	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	49000.00	Bensin	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fed0-75e7-b2d5-865ca3d64d91	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-02	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	52500.00	Bensin	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fed3-7649-b846-18d7f9f346e1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-07	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	48500.00	Bensin	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fed6-7337-89ec-72f9297d2031	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	29500.00	Bensin	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fed8-7eb0-94b9-68a38d5848ba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-17	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	8000.00	Tol	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fedb-7b6c-91d3-23e05d706191	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-11	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	8000.00	Parkir	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fede-7d9d-acde-f717815e5a14	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	13000.00	Parkir	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fee2-74dd-8fb0-96076318c091	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-04	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	48500.00	Bekal	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fee7-7bf3-9b57-8d80eb81995b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-02	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	39500.00	Uang saku	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-feec-7f53-80de-c7bf561aafb2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	33000.00	Bekal	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fef3-7502-8eec-b9d2e4547990	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-24	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	42500.00	Bekal	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fef9-7547-9196-76f3fe0a7bb1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-11	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-fefe-7dca-a078-0711ef37b977	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-19	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	222000.00	Popok	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff04-730a-94be-b6b86be16228	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-07	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	244000.00	Susu	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff09-76e9-8a49-c8384f3fb2a7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-26	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	189500.00	Perawatan diri	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff0e-7537-8e9d-bb658d52a806	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-12	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	106000.00	Buku	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff13-7472-b68f-a9ed1c7d20f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-04-23	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	179500.00	Apotek	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff18-791a-826d-43a0f23e4a24	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-20	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	133000.00	Bioskop	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff1d-77df-aeba-6bf555f28344	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff20-741c-8132-c2c8804629a9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-20	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	61500.00	Infak	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff22-7f33-8687-06ff342c40de	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-23	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	83500.00	Infak	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff26-7a5e-aa87-dd3c498df096	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-18	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-7a4d-8a69-7f677d44f4ba	\N	2750000.00	Proyek sampingan	\N	\N	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff2d-7083-bb63-08e2af3868c5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1460472.00	Pokok: KPR rumah	debt_payment	01a2d150-ff2b-785a-a113-d42a20b74aa7	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff2f-78e1-bcb1-5a088157f197	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2189528.00	Bunga: KPR rumah	debt_payment	01a2d150-ff2b-785a-a113-d42a20b74aa7	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff36-7553-99ef-89bfffbe2f48	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	563018.00	Pokok: Cicilan laptop	debt_payment	01a2d150-ff34-7d74-8ab2-d9590b0425cd	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff38-7964-99aa-afa703890ade	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	86982.00	Bunga: Cicilan laptop	debt_payment	01a2d150-ff34-7d74-8ab2-d9590b0425cd	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff3f-76d9-bf95-a3016b2f75b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d150-ff3d-7ebc-994d-39a1a72df821	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff48-7bca-bb51-0486bf22e5b1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1000000.00	Beli Reksa dana indeks	investment_trade	01a2d150-ff44-714b-a68a-b43280cf0ad2	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff54-71ef-8d64-03c450921159	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-12	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	4960000.00	Beli Emas Antam 2 gram	investment_trade	01a2d150-ff4f-7a08-9a59-a75aef06d955	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff7f-7008-ab5b-6464dc4ee88d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff88-7774-ad51-9944612eb47f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff91-7b2f-9de2-e0199cdfc899	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ff9a-7f5c-a376-4be4dff2fc44	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ffa4-724d-8480-9e7a10b5d895	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-04-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-04-30 00:00:00	2026-04-30 00:00:00
01a2d150-ffce-7c0c-8c71-19a742cd5b18	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-ffd2-78b0-b4ed-e5eb6a993392	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d150-ffce-7c0c-8c71-19a742cd5b18	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-ffd5-7122-b668-6662edf7fd4a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-ffd8-7c6a-b353-11bfeae44c26	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d150-ffd5-7122-b668-6662edf7fd4a	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-ffdb-75be-b9a2-a7ba3ca5861c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-ffdf-7845-a8c1-2e3980ca72f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-ffe3-71a1-acd0-006d01c8f6e6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-ffe6-7a10-94d8-1ade01743311	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	66500.00	Ikan dan ayam	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-ffed-7b68-9384-5c89abe7f9c1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-19	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	153000.00	Sayur dan buah	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-fff3-78dd-aa7c-289c01125092	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-21	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	160000.00	Sayur dan buah	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-fff8-7922-ae58-eaec853480f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-13	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	121500.00	Sayur dan buah	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d150-fffe-7774-9b0a-04257ad0ff92	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-14	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	71500.00	Pasar	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0003-7943-b5fa-dc1d9ab69c84	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-21	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	82500.00	Sayur dan buah	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0008-7c1c-8f49-58d94f06a119	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-25	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	220000.00	Beras dan minyak	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-000e-7897-8d6c-941239b66b9f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-08	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	231000.00	Belanja mingguan	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0012-7fc2-bba1-759dfe4764c4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-18	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	43500.00	Makan siang	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0017-7b58-b306-7aba29a5f057	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-14	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	34500.00	Sarapan	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-001a-7ba1-83de-a49b4f6cebd0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	42000.00	Sarapan	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-001d-7d70-955d-af0e9be41e7a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-16	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	30500.00	Sarapan	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0020-7808-be06-a75e37d6c9aa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-06	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	44500.00	Sarapan	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0023-7778-b49e-67f308666211	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-18	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	35500.00	Makan siang	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0026-782d-81a3-76d2ea81e3dc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-15	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	19500.00	Kopi	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0029-77ba-95a4-9ccf9de4977a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	35500.00	Camilan	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-002c-7964-8632-55d680fa0bd4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-27	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	36500.00	Kopi	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-002f-7c24-af9d-2eb95d0cb9b4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-17	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	151000.00	Makan bersama keluarga	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0033-7d58-a4c6-46ac82da9f95	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-20	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	297500.00	Makan bersama keluarga	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0036-7e87-b3aa-89c5d8d11a41	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-07	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	44000.00	Bensin	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-003a-7737-b8c6-9e1cbf6822a4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-21	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	50500.00	Bensin	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-003d-793f-978d-525c8277c3c1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-13	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	43500.00	Bensin	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0040-792f-ac63-3d79b3e8d874	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-27	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	31000.00	Bensin	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0043-7f47-ae20-6dc3f0af1db8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-19	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	5500.00	Parkir	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0046-7ee5-b407-435c923dbde6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-18	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	4500.00	Tol	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0049-7da5-8219-c9a4fd2cb676	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-16	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	13500.00	Parkir	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-004d-745a-819b-41f9732e2433	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-17	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	47500.00	Bekal	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0053-73ba-a474-09a9e9e1ffe0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-23	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	38500.00	Uang saku	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0059-700c-9ab8-634586ad06d4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-25	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	27500.00	Bekal	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-005e-7b02-9016-9e18a563f118	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-27	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	31000.00	Bekal	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0065-72f9-8a5c-b9ba644c13f4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-08	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-006a-77c2-8426-19cdf5143f9e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-22	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	210000.00	Susu	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-006f-776c-a834-5a78eada0129	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-12	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	160500.00	Susu	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0076-7818-8ebb-1a9a5e1d24af	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-22	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	288000.00	Perawatan diri	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-007b-7462-9b4e-9253f65cf4a9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-28	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	132000.00	Buku	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0080-7b5c-b782-74b09f64d3ac	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-05-23	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	95500.00	Apotek	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0085-7835-ac07-b97cd82f8a90	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-06	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	118000.00	Bioskop	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0089-7c00-9f73-d77164f6bce6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-21	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-008c-771e-90c9-62c5d902b073	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-23	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	79500.00	Infak	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-008f-7558-8e9f-3227fc0409d2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-02	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	60500.00	Infak	\N	\N	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0096-7c14-a672-ff7e76e66380	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1470817.00	Pokok: KPR rumah	debt_payment	01a2d151-0094-7c04-af63-632ca6783e5c	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0099-712b-830e-fa3ff287654a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2179183.00	Bunga: KPR rumah	debt_payment	01a2d151-0094-7c04-af63-632ca6783e5c	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00a0-791e-9566-ec35496734f7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	574388.00	Pokok: Cicilan laptop	debt_payment	01a2d151-009e-7ce1-b796-276309409e5a	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00a3-743d-8f0f-f9ee27d5c82d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	75612.00	Bunga: Cicilan laptop	debt_payment	01a2d151-009e-7ce1-b796-276309409e5a	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00a9-796c-a83d-6b2779cd851c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d151-00a8-7256-8c94-d9b720480d72	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00b2-7cf1-b8b9-661792ebba17	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	999999.95	Beli Reksa dana indeks	investment_trade	01a2d151-00ad-7bb6-b051-406b207785b5	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00be-7ef9-889b-105f756f9ee4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-14	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	871500.00	Beli PT Contoh Tbk	investment_trade	01a2d151-00ba-73f3-a573-de81453a6843	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00ef-7ae9-89a0-a5e73f5dcc3d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-00f9-75f7-94ae-4d5edc233c31	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0104-7a72-a4cd-cd2fbd46bf41	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-010f-7395-8250-2f73f96102d1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0118-762d-84e1-393f8dba7e84	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-05-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-05-31 00:00:00	2026-05-31 00:00:00
01a2d151-0143-7bbe-8a4f-13977acb9720	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0147-7ee5-8313-f8f5200a282d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d151-0143-7bbe-8a4f-13977acb9720	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-014a-7b81-a96b-44c98bb37788	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-014e-7ca7-8c9c-7f90f2142c07	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d151-014a-7b81-a96b-44c98bb37788	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0151-7758-a2c7-89c6678f7df5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0155-7a24-8e60-a79680d753be	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0159-7c24-b3f4-6552d4300bcb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-015d-7472-b561-04d4dfe123d0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	147000.00	Sayur dan buah	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0163-77f3-bce3-bd8fb2806cb4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-21	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	85500.00	Sayur dan buah	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0169-7b16-b232-d2325e19f656	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-08	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	56000.00	Sayur dan buah	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-016f-7add-a494-ddf93a8ca836	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-19	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	135500.00	Sayur dan buah	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0175-7e6e-abe7-1e4d21a32e49	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-10	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	101000.00	Ikan dan ayam	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-017b-7ef1-9e4e-fcc8effb988e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-15	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	97500.00	Ikan dan ayam	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0182-7220-a0da-6c29aed916d6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-12	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	285500.00	Belanja mingguan	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0188-71f3-8226-3e2c5bb88b31	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-07	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	218500.00	Beras dan minyak	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-018e-73b2-a589-e6ff184ddecb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	35000.00	Makan siang	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0193-7f1e-adf7-f99d7ba40b65	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	28500.00	Sarapan	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0197-71a9-a009-4dabd51ef642	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-28	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	24500.00	Makan siang	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-019a-71a5-a9af-e918f14d5a78	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-25	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	18500.00	Makan siang	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-019d-718d-a100-125a4fe71859	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-22	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	27500.00	Makan siang	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01a0-7199-84ae-45550c23993b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-25	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	23500.00	Sarapan	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01a3-724d-a59a-f9616139dafa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	27000.00	Camilan	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01a6-72f9-9e82-489047578f10	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-21	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	20000.00	Kopi	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01a8-7fe3-8a47-5fc6e7e143e2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-22	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	27500.00	Camilan	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01ab-7e0c-9d0d-7a1c83a60379	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-17	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	315500.00	Makan bersama keluarga	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01ae-7a72-be53-b43e74a51ffb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-15	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	248500.00	Makan bersama keluarga	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01b1-7820-9b4a-7ba3195202b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-10	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	33500.00	Bensin	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01b4-768b-a19a-ecdf93180753	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-08	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	30500.00	Bensin	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01b7-73b2-8b2d-ae13f3848e2e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-27	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	36500.00	Bensin	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01b9-7ec8-8544-0ed34bbbf4ec	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-13	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	51500.00	Bensin	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01bc-79d7-a3b7-55beaaebd548	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-21	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	13500.00	Tol	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01bf-7624-aff3-b3b9420887b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-15	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	12000.00	Tol	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01c2-734f-8e26-70dcc5ca1465	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-25	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	14000.00	Parkir	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01c5-7385-8bbf-7e46f85a6d31	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-10	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	21500.00	Uang saku	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01ca-78b0-a0dd-c861d2b4d89f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-06	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	27500.00	Uang saku	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01d0-793b-b6fe-a032edfeaeeb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-24	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	43000.00	Uang saku	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01d6-7cfd-bdab-3f398a949e31	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-13	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	46000.00	Uang saku	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01dc-7cf1-a323-603662bafd0a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-09	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01e2-7a4d-8ca2-dec6d5b081bc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-15	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	278000.00	Popok	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01e8-748f-90d5-aef12114102a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-16	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	136000.00	Popok	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01ee-747a-a192-0e6bafce3d54	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-09	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	263000.00	Perawatan diri	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01f3-7137-a2c4-65fc91b64756	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-17	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	112500.00	Buku	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01f7-77f3-945f-4a9ee3fa1de1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-06-20	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	167000.00	Apotek	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-01fc-74f9-ae29-9a6e6ba8bf76	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-06	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	173000.00	Tiket wisata	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0200-7d1a-9d5a-27c8385134f0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-13	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0203-7814-bc20-c2b605af3468	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-15	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	26000.00	Infak	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0206-7791-8ba9-391e07306c34	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-15	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	35500.00	Infak	\N	\N	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-020e-7933-9aa5-72615f8457d7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1481236.00	Pokok: KPR rumah	debt_payment	01a2d151-020c-7e1c-85e1-f9652e8bd74d	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0211-730a-a70e-143ba34e813c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2168764.00	Bunga: KPR rumah	debt_payment	01a2d151-020c-7e1c-85e1-f9652e8bd74d	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0218-75f3-a3b6-d51745ace612	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	585988.00	Pokok: Cicilan laptop	debt_payment	01a2d151-0216-7cfd-a87a-4decef33dc4d	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-021b-710a-b059-8dc77f612e36	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	64012.00	Bunga: Cicilan laptop	debt_payment	01a2d151-0216-7cfd-a87a-4decef33dc4d	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0222-727e-ad4c-4c6960027094	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d151-0220-786a-9b6b-351749167275	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-022b-74b0-9449-8440f212ea3a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1000000.04	Beli Reksa dana indeks	investment_trade	01a2d151-0226-7981-9497-c9669a1c1c39	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-025e-7e6a-80b3-664f7419a948	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0269-785a-89d5-c57bb631912b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0273-71ca-8bc3-daa4541db026	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-027d-70f5-8ded-79b3e4ecd8ef	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-0286-7347-b2bb-ad9ab695ff6b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-06-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-06-30 00:00:00	2026-06-30 00:00:00
01a2d151-02b4-71d7-89ac-557fc657a01e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02b8-7795-9965-5fb035b2cf99	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d151-02b4-71d7-89ac-557fc657a01e	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02bb-74fd-af6e-efd276c451d7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02bf-7312-8301-8b1db0f6023a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d151-02bb-74fd-af6e-efd276c451d7	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02c2-70f5-8a59-2fb0fd472a70	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02c6-7a20-a710-82526163f3fd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02ca-7b37-a161-7abb64882090	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02ce-78a3-bebf-8649f378633b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-20	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	119500.00	Ikan dan ayam	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02d4-7d33-a147-179748fcfd27	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-03	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	124000.00	Pasar	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02db-709f-bc27-356317fe6d95	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-03	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	76000.00	Sayur dan buah	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02e1-747a-a23d-ca0d931a3b6a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-27	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	122000.00	Ikan dan ayam	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02e7-7635-8d0b-529385dd64cd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-04	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	148000.00	Ikan dan ayam	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02ec-7964-a9b8-16f2329b2aa1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-06	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	57000.00	Ikan dan ayam	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02f1-78f9-9673-a5885fdf352e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-07	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	254000.00	Beras dan minyak	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02f6-7764-ac6f-4d523ca2a842	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-12	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	301500.00	Beras dan minyak	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-02fb-7628-8ac9-4c977c72c1df	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-24	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	38000.00	Makan siang	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0300-78e9-a072-c611b9f59ff0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-09	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	44500.00	Makan siang	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0303-77fb-b903-d836344e72c7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-10	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	26500.00	Sarapan	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0307-7483-b7c9-9027d0689fc6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-07	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	38500.00	Makan siang	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-030a-796c-b876-e02abb8fce21	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-05	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	30000.00	Makan siang	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-030e-7051-8433-b68df29e30f6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-26	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	20000.00	Sarapan	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0311-75e7-82c5-1c1cebaf1cdb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	28000.00	Camilan	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0314-78cc-b4c7-c9d359e73f7c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-09	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	36500.00	Kopi	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0317-7c49-acd1-8e94b2959830	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-12	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	19500.00	Camilan	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-031a-7f37-be97-4bfc0afaed46	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-15	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	234500.00	Makan bersama keluarga	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-031e-757c-8c88-6d83ffbe2001	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-01	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	165500.00	Makan bersama keluarga	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0321-76cc-8fa6-9a94df4168f3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-09	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	55500.00	Bensin	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0324-7916-a589-21a2c03b1b76	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-08	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	48000.00	Bensin	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0327-7fdb-a177-487189b6ef2e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-13	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	40000.00	Bensin	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-032b-7097-9bbc-069804030cea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-27	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	51000.00	Bensin	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-032d-7e20-851c-5632b6e1898c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-10	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	10500.00	Tol	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0330-7c9b-810d-63022125f214	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	10000.00	Tol	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0333-7960-bd00-d2b3721c7e94	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-27	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	7000.00	Tol	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0336-7ccc-8fc2-73334aeb8be5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-23	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	40500.00	Uang saku	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-033d-7933-aa89-95139fff9989	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-02	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	46000.00	Uang saku	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0342-7bae-9a4f-80eca3ba9236	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-21	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	40500.00	Uang saku	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0348-769b-8f4e-a87fd1ee8e14	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-09	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	44500.00	Uang saku	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-034e-7116-a597-919e5a7484d6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-19	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0353-7018-bfd0-4716d3076b7f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-08	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	279500.00	Popok	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0358-7408-a0cd-3ed4478fb8ac	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-28	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	259500.00	Popok	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-035e-74f5-843a-8677f776fbe1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-13	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	225500.00	Perawatan diri	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0363-73db-b9cc-3d7d9977cca4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-15	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	89500.00	Futsal	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0367-7bdf-99b7-733b3e856376	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-07-06	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	104500.00	Apotek	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-036d-7649-87b5-188e7b1acd98	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	131000.00	Tiket wisata	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0371-7ab4-a72c-af85b40f1db7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-25	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0374-7b2f-9611-688b1cfdc353	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-10	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	33000.00	Infak	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0377-787e-89ff-40fc6baeed17	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-03	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	91500.00	Infak	\N	\N	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-037e-7231-8f75-d68d5ed8ffbf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1491728.00	Pokok: KPR rumah	debt_payment	01a2d151-037c-74bc-af93-5be649b674df	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0380-78e1-849a-8f3438a200ea	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2158272.00	Bunga: KPR rumah	debt_payment	01a2d151-037c-74bc-af93-5be649b674df	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0387-7851-b1c0-e702af6caef5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	597821.00	Pokok: Cicilan laptop	debt_payment	01a2d151-0386-705a-86f7-41d70d0664c6	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-038a-784d-a2cf-8fececae6a70	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	52179.00	Bunga: Cicilan laptop	debt_payment	01a2d151-0386-705a-86f7-41d70d0664c6	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-0392-7a3d-980c-d2b8915b0fd9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d151-0390-7c0c-a710-5a408598b4d1	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-039c-7e5e-b845-5891a872cdf3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	999999.95	Beli Reksa dana indeks	investment_trade	01a2d151-0397-798d-9460-e629c5b4647c	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03a9-7133-8f87-1ddfef10b4a6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-09	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	537500.00	Beli Tabungan Emas (Tring)	investment_trade	01a2d151-03a4-7824-a5c8-85c3e5a70fb6	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03d7-70c8-adac-c6e7b9496720	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03e0-7e0c-adc1-d188b14a48c9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03eb-7083-bc82-a2d5c75c0d79	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03f4-7e9f-8667-0457c8209725	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-03ff-711a-a06a-3fc989b4c4af	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-07-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-07-31 00:00:00	2026-07-31 00:00:00
01a2d151-042c-734b-bb4f-20f1b5457daf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0430-7456-9491-04eb3faf92fe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d151-042c-734b-bb4f-20f1b5457daf	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0433-700c-9d35-2b9b01f11b8a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0437-7062-96f4-21d2dc91ecc8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d151-0433-700c-9d35-2b9b01f11b8a	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0439-79ef-a66f-5541f3f3a26a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-043d-7b47-9770-2f46c31d3452	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0441-7bef-9871-ae38d5af901a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0444-7e1c-8dd7-7415b285acda	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-13	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	90500.00	Ikan dan ayam	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-044a-78b8-87cc-377e6d615f2e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-22	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	77500.00	Sayur dan buah	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-044f-7c45-9cec-cd0d33f8d7aa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-18	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	72500.00	Ikan dan ayam	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0454-7791-abed-49ba8a3ccf3d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-21	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	82000.00	Sayur dan buah	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-045a-7770-85e3-82c53c16b109	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-09	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	69000.00	Sayur dan buah	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0460-79ef-8866-991856e7f357	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-11	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	56000.00	Ikan dan ayam	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0467-7116-a25e-86902f34df70	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-21	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	255500.00	Belanja mingguan	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-046d-70b8-be47-510bb80d2524	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-19	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	241000.00	Belanja mingguan	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0472-77a1-848f-66f4c000d886	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-24	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	42500.00	Makan siang	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0477-7a8b-a12a-782ad880ac89	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-27	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	27500.00	Sarapan	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-047b-772f-89ca-1daf04b237b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-14	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	39500.00	Sarapan	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-047e-7ca7-b86c-c1f81e3de4aa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-14	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	21500.00	Makan siang	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0481-7b2f-93e3-ef5372d287b3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	27000.00	Sarapan	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0484-7856-832a-c804c04db62d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	23000.00	Sarapan	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0487-74d9-a789-bb150b1fbfb4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-07	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	22500.00	Kopi	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-048a-73b6-a4dc-85c7dea8323f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-12	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	40000.00	Kopi	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-048d-7916-a1bb-b2933c528713	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	23000.00	Kopi	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0490-7d7c-84af-454b12a6092d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-03	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	273000.00	Makan bersama keluarga	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0493-7991-b6ec-0f331fb309b2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-18	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	193500.00	Makan bersama keluarga	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0496-7985-b50d-cc5c576de715	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-21	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	28500.00	Bensin	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-049a-7581-a0d0-c85a8ece5ebd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-08	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	51500.00	Bensin	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-049d-7a4d-ab03-cff83d8bce04	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-24	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	45500.00	Bensin	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04a1-715c-afd4-1aef00d20785	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	27000.00	Bensin	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04a4-73a9-a7b6-5c789d41b9ec	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-09	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	12000.00	Parkir	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04a7-78d4-8598-8eb2d8dad154	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-09	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	8000.00	Parkir	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04aa-7747-9c6a-d3c0b6e3183e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	12000.00	Parkir	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04ad-7c18-8e4c-2ed76bddd88f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-26	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	20500.00	Uang saku	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04b3-7bae-aa91-22c4d55efebf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-26	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	41500.00	Uang saku	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04b8-7cac-a79b-17793b46f193	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-12	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	37000.00	Uang saku	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04be-78e9-b25b-36189b774474	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-19	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	49500.00	Bekal	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04c3-7bba-b082-093cf6201943	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-18	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04c9-7122-81b3-b7ade1048242	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-27	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	266000.00	Susu	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04ce-7420-858f-5dce5a1fe2ab	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-19	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	132000.00	Popok	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04d3-772f-ac64-88db1b32bd71	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-17	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	182500.00	Perawatan diri	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04d7-7ddf-a275-65d07ee44902	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	63000.00	Futsal	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04dc-7312-b700-78dbf126dc0a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-08-16	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	197000.00	Apotek	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04e1-7e83-85f9-b03d43ac9f01	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	133000.00	Tiket wisata	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04e7-7476-be92-c53e33d7229f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04ea-79df-80ab-7a6494cc4060	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-26	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	23500.00	Infak	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04ed-7c00-8b39-c7d8661de1b7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-19	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	89500.00	Infak	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04f1-7ddf-90cd-421be0dc797d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-18	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-7a4d-8a69-7f677d44f4ba	\N	2750000.00	Proyek sampingan	\N	\N	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04f8-70cc-a802-63303ed2cde5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1502294.00	Pokok: KPR rumah	debt_payment	01a2d151-04f6-7a18-99a9-0b218b86780c	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-04fa-75b6-8a9d-4ce4f275bffe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2147706.00	Bunga: KPR rumah	debt_payment	01a2d151-04f6-7a18-99a9-0b218b86780c	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0501-7b26-bf69-51e457e028ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	609894.00	Pokok: Cicilan laptop	debt_payment	01a2d151-0500-74ed-96a8-e340743cbd02	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0504-7116-ac63-4ac7f5e7cff6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	40106.00	Bunga: Cicilan laptop	debt_payment	01a2d151-0500-74ed-96a8-e340743cbd02	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-050b-7933-ade5-d9d8f6ee3c9d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d151-050a-7195-a55d-b133c0558c1b	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0516-793f-af62-13b9cd3af862	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	999999.96	Beli Reksa dana indeks	investment_trade	01a2d151-0510-7e4d-842f-e3c610e0afc5	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0522-7ac4-8061-0ddb967470b6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-14	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	797500.00	Beli PT Contoh Tbk	investment_trade	01a2d151-051e-72b8-becf-375ebce9e9bf	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0550-70f9-a485-a31b300df6a7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0559-7d8d-9aa1-2e54b24407be	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0564-72fd-ab47-67cd09b5f8bc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-056d-7639-9bf1-2139301aae8e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-0576-78ed-a2de-78bb843ccbf4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-08-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-08-31 00:00:00	2026-08-31 00:00:00
01a2d151-05a3-7322-9f75-b9c5159bf721	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05a7-72b0-855e-e8a3b7fde84b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d151-05a3-7322-9f75-b9c5159bf721	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05a9-79ae-ac79-11dd11e973ab	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05ad-7862-8c29-a96089ebd144	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d151-05a9-79ae-ac79-11dd11e973ab	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05af-7dce-8a53-434e2f29fc56	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05b3-799d-8919-7ec173c9d260	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05b7-7368-a1a1-b32bf44d519f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05ba-782d-97f2-6559855376c2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-25	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	139000.00	Sayur dan buah	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05bf-7f2b-8f7a-83cafa499b3d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-06	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	63000.00	Ikan dan ayam	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05c5-7462-8cad-301a32334e4f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-15	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	129000.00	Pasar	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05ca-79ef-9aa2-222eea584a2f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	77500.00	Sayur dan buah	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05cf-7ec0-a489-82a98b1d53c7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-23	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	156000.00	Ikan dan ayam	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05d5-7560-9d2f-7480e4eeb369	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-27	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	134500.00	Sayur dan buah	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05da-7872-8204-16a5b058339b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-23	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	256500.00	Belanja mingguan	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05df-7a83-9beb-10e30fc9a572	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-26	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	332000.00	Beras dan minyak	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05e5-780c-b3c9-621eb87206a4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-20	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	27000.00	Makan siang	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05ea-7800-a2b9-206d6c8e79c8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-26	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	43000.00	Makan siang	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05ed-7676-9440-7ce9f2b81235	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-13	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	23500.00	Makan siang	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05f0-7439-81e6-c91f04a4b057	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-28	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	36500.00	Makan siang	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05f3-7a9b-b6fe-f317ef42e449	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-26	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	32500.00	Makan siang	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05f6-7a4d-9687-46f609290515	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-20	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	39500.00	Sarapan	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05f9-7b85-9679-e882e76fb053	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-28	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	38000.00	Kopi	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05fc-7afd-9ac1-ff533f4a164e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	40000.00	Camilan	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-05ff-7856-9758-1c87d1bb4a84	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-08	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	32000.00	Camilan	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0602-7cb4-8006-33fe9332c01b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-16	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	219500.00	Makan bersama keluarga	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0605-7a9f-9be6-9fed47ff1fd8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-01	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	261000.00	Makan bersama keluarga	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0609-7045-b848-233ad1c58f7b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	28500.00	Bensin	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-060c-7428-8cce-30db84e6ef0d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-21	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	43500.00	Bensin	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-060f-7599-a56a-d832ba6d795e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-09	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	40000.00	Bensin	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0612-7778-9b51-e6e921c7fd67	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-18	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	54000.00	Bensin	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0615-7378-b926-ab852e9102ff	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-17	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	7500.00	Tol	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0618-7112-a30e-6e3798e97618	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-16	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	12000.00	Tol	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-061b-73a9-aeca-1bf60c8b2d19	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-19	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	4500.00	Tol	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-061e-77e7-89c0-1977d5a0f6bb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-13	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	38500.00	Uang saku	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0624-781c-8d9f-ce7cc509f4c2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-04	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	50000.00	Uang saku	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-062a-7968-9e65-64f0e4a1f1d2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-19	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	28000.00	Uang saku	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0630-7410-97af-62783ee16900	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-02	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	33000.00	Bekal	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0636-70d4-a594-277c2cbfc7da	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-12	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-063b-7010-b502-58ecfcdb975a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-02	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	167000.00	Popok	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-063f-7f3b-bf7b-9cb3563d57b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-24	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	198500.00	Susu	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0645-7c8f-8eb1-1486ecdb941b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-07	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	215000.00	Perawatan diri	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-064a-7b68-8f0c-b61ec2bc6a8d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-05	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	86000.00	Futsal	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-064f-7856-bf64-11a02482a3a2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-09-23	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	99000.00	Apotek	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0654-7574-bf91-3e2bb56b5e05	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-22	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	138500.00	Tiket wisata	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0659-75be-ab28-74d25dcbe8e5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-27	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-065d-705a-ab09-0cb45167eb7f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-04	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	23500.00	Infak	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0660-727e-943a-ce1f376cef87	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-18	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	26000.00	Infak	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0666-7b7c-9bae-78362567f180	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1512935.00	Pokok: KPR rumah	debt_payment	01a2d151-0665-72e1-adf9-75ca5f72996f	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0669-701c-a89b-96aee153e3d0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2137065.00	Bunga: KPR rumah	debt_payment	01a2d151-0665-72e1-adf9-75ca5f72996f	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0670-75ca-b4e3-b0f10ed37e82	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	622211.00	Pokok: Cicilan laptop	debt_payment	01a2d151-066f-7039-8ce3-f1fd1d8c91f7	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0672-77e3-8b42-8ffba3fc9b6c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	27789.00	Bunga: Cicilan laptop	debt_payment	01a2d151-066f-7039-8ce3-f1fd1d8c91f7	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0678-788b-86c7-7b1829b33c8d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d151-0677-734b-952d-4aa826c5abcd	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-067c-791a-8f66-a70bd0958b5b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-10	expense	01a2d150-faea-77f7-a15a-17210cb000ae	\N	01a2d150-f850-781d-a864-42a2906e21fb	01a2d150-f829-7210-8f49-f8f2035f8390	420000.00	Sepatu sekolah	\N	\N	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0685-7712-ad13-95b14014053a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1000000.06	Beli Reksa dana indeks	investment_trade	01a2d151-0680-78c8-9e25-9861c4e0fa81	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-0692-747a-a5a4-311eb1e54dc9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-12	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	4420000.00	Beli Emas Antam 2 gram	investment_trade	01a2d151-068d-75f3-b5ec-0a195c181446	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06c7-7364-8e1d-f99f15b2ece9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06d3-759d-ab41-7d2156707185	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06dd-7e3d-9472-2378acf102ce	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06e6-7ed4-8b32-c88827957586	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-06f0-734f-b435-8c8857272dba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-09-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-09-30 00:00:00	2026-09-30 00:00:00
01a2d151-071a-7239-997c-4988ee57f823	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-071d-7e93-9b4a-b0f9ad29aedf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d151-071a-7239-997c-4988ee57f823	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0720-7672-bf40-1637449ac7bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0724-70ac-8a39-b5ef2ceff0b7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d151-0720-7672-bf40-1637449ac7bf	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0726-76e5-8036-b9f0b8b8e228	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-072a-716c-9a09-86f011b67a78	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-072d-7a31-9b11-138affed8ad6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0730-7af9-b38a-29e636b11795	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-04	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	78000.00	Sayur dan buah	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0736-7570-9344-cc63a868e4b6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-09	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	82000.00	Sayur dan buah	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-073b-7b02-ac64-0261ff105e35	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-16	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	69000.00	Ikan dan ayam	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0740-7e18-b927-f389565af71e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-24	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	158500.00	Ikan dan ayam	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0746-73f7-ae94-95ae462f84fb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-13	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	52000.00	Sayur dan buah	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-074b-7651-a8c0-83f0cdbeac38	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-20	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	114500.00	Pasar	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0750-76ed-96bd-60d5a6c715aa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-02	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	224000.00	Beras dan minyak	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0756-721c-b345-a092461d610d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-27	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	223000.00	Beras dan minyak	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-075b-750e-8a43-35da6dabcd74	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-14	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	29000.00	Sarapan	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-075f-7db2-9329-8b8e6c7c208c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-28	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	26000.00	Sarapan	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0762-7af5-9131-310f6a036544	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	40000.00	Sarapan	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0765-7818-b28d-051994e690d6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-06	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	38500.00	Makan siang	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0768-7389-a324-a556651aa5b0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-10	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	42500.00	Makan siang	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-076a-7f1a-8175-f362759ea198	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-18	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	40000.00	Sarapan	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-076d-7bd7-a2a8-4535db1083b6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-07	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	25000.00	Camilan	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0770-7760-a907-ef262e0c253a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-22	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	20000.00	Camilan	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0773-73d2-ae79-d5328e2d769e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	18500.00	Kopi	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0776-70e1-becf-90d75ba6f581	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-11	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	197500.00	Makan bersama keluarga	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0778-7b81-935e-1a84879aeff3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-10	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	204000.00	Makan bersama keluarga	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-077b-770e-8d56-da937dfd0d1f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-21	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	46500.00	Bensin	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-077e-770a-b642-a36d47d4570c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	51000.00	Bensin	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0781-720c-b7d2-2df73bcaa185	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-17	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	39000.00	Bensin	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0784-7000-9562-d382ffd40258	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-05	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	26500.00	Bensin	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0786-7c18-9553-d027f9b99f08	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-20	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	10000.00	Parkir	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0789-784d-bfbe-6ef8e63a9b28	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-17	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	7500.00	Parkir	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-078c-740c-b735-29ecc46e015f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-07	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	11000.00	Tol	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-078f-751e-b028-bcb522016f6a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-21	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	25500.00	Bekal	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0795-77ef-8f7b-208cba063eba	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-08	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	39500.00	Bekal	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-079c-7312-b690-77b97b0e402d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-07	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	48500.00	Uang saku	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07a1-7deb-bd12-3cdcd206d3be	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-02	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	21000.00	Bekal	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07a7-7693-922d-c3101cf61878	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-17	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07ac-7c87-b80f-a57313f59889	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-05	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	134500.00	Susu	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07b2-74a7-9be4-f096b045b578	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-13	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	176500.00	Susu	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07b7-7bd2-993a-b3f2e732ef02	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-27	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	122500.00	Perawatan diri	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07bc-7d89-8254-8e1bd4602fb1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-12	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	115500.00	Buku	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07c1-7db6-b179-28236fe2f61a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-10-10	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	164000.00	Apotek	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07c6-7bdb-81d5-07c0ab39ae25	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-22	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	98500.00	Bioskop	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07cb-7604-8e36-c624d4701e92	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-13	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07ce-74c0-81b8-d459313c891b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-19	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	85000.00	Infak	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07d0-7f43-89e2-2a9b30af4ca9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-16	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	72000.00	Infak	\N	\N	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07d7-75ef-804f-5030169ffa54	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1523652.00	Pokok: KPR rumah	debt_payment	01a2d151-07d5-7c87-b6bb-e38d1116ab3e	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07d9-7b22-897a-c038a372f6a0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2126348.00	Bunga: KPR rumah	debt_payment	01a2d151-07d5-7c87-b6bb-e38d1116ab3e	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07e0-7570-80cb-545eb3bb3024	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	634776.00	Pokok: Cicilan laptop	debt_payment	01a2d151-07de-7e24-a7e4-0d37beea77f0	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07e2-7b3b-9097-1ef743573312	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	15224.00	Bunga: Cicilan laptop	debt_payment	01a2d151-07de-7e24-a7e4-0d37beea77f0	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07e9-7c04-95a7-cf4fda28307f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d151-07e8-72bc-ae6e-7b3800d591c5	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07f4-7641-b26a-f8d730102eb9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-05	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-faea-77f7-a15a-17210cb000ae	\N	\N	420000.00	Bayar SPayLater: Sepatu sekolah	credit_payment	01a2d151-07f1-7def-a93f-6657e67434f7	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07f7-7031-8c18-41e1424af3d7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85e-73a9-ac02-024f96212075	\N	12400.00	Bunga SPayLater: Sepatu sekolah	credit_payment	01a2d151-07f1-7def-a93f-6657e67434f7	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-07ff-70d4-b544-b9e80b49e136	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1000000.06	Beli Reksa dana indeks	investment_trade	01a2d151-07fa-7035-9733-ecfb3a407495	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0831-731a-84bb-6673509ab2bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-083b-76e1-baf3-57594ca56286	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0845-768b-becf-af3f880c8389	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-084f-76a3-a88f-925fc8f7e9f5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0859-75b6-8198-724db0328008	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-10-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-10-31 00:00:00	2026-10-31 00:00:00
01a2d151-0886-754b-985d-2537030b9c46	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-088a-7272-927a-a50fe90fcd09	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d151-0886-754b-985d-2537030b9c46	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-088c-7c28-8e21-a8736613a3fd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0890-7828-a5d0-4d762417c6c5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d151-088c-7c28-8e21-a8736613a3fd	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0893-72f9-b39a-3237e4f71bb8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0896-7df7-b9d1-2a0a6d051726	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-089a-7d43-9735-8a21551f6991	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-089e-74b0-9ce9-1a98b275db37	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-10	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	127000.00	Ikan dan ayam	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08a4-73d2-bce4-086b8304742d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-03	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	154000.00	Sayur dan buah	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08a9-7c00-939d-365aff2c0878	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-18	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	90500.00	Sayur dan buah	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08af-723d-a028-097f40db5d5b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-03	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	75000.00	Pasar	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08b4-77df-9d73-a1e096c02c9d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-10	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	74000.00	Ikan dan ayam	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08ba-743d-9d28-6deaa65529dc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-25	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	72500.00	Pasar	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08c0-7564-a559-e770267df5e4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-25	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	329000.00	Beras dan minyak	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08c5-787e-b1cd-238025c72e82	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-22	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	280000.00	Belanja mingguan	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08ca-7774-8fbf-c692474a72df	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-26	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	36500.00	Makan siang	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08cf-732f-a6d8-4c6d62653489	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	43500.00	Makan siang	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08d2-748f-b32b-52cdc42eb31d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-28	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	38000.00	Sarapan	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08d5-73f7-acd2-addb6d66d5d9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	27500.00	Sarapan	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08d7-7e83-8fbd-b7117afbee99	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-10	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	27000.00	Makan siang	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08da-7d37-93e9-92e5ee4d33fa	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-15	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	25000.00	Makan siang	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08dd-79c6-b874-355fbaec87f2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-23	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	23500.00	Camilan	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08e0-7781-8587-a1b2af81701a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-13	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	24000.00	Kopi	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08e3-752f-8e81-438453e36bb3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-22	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	24500.00	Kopi	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08e6-7370-85a7-7e4accce4aa8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-12	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	286500.00	Makan bersama keluarga	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08e8-7d68-9c9c-57cff3680b5d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-05	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	293500.00	Makan bersama keluarga	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08eb-7912-9c21-a202e346231a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-16	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	29500.00	Bensin	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08ee-74c8-9f81-beb209b41874	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-08	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	42000.00	Bensin	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08f0-7e8f-a21c-77ee4ce9c30e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	54000.00	Bensin	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08f3-7b81-b881-b9222f5f7860	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	53500.00	Bensin	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08f6-7a28-858b-916c0ca3d1a3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-20	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	9000.00	Parkir	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08f9-7706-93f4-be9d50f86aca	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-22	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	10500.00	Tol	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08fc-7391-84ef-0d36a5ee9083	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-10	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	4500.00	Parkir	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-08ff-79f3-b3b8-b0227e8d66e5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-21	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	21000.00	Bekal	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0905-77ae-a3d4-164e87c5b853	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-07	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	48500.00	Bekal	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-090c-7a9b-93a4-05b6647cb56d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-20	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	20500.00	Bekal	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0912-7d89-87ae-409884b4f59b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-13	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	30000.00	Uang saku	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0918-7edd-9b69-d5fa1b035a8c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-24	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-091e-71c2-9e81-783617e18058	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	273000.00	Popok	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0922-784d-b610-f6231a7ed05b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-08	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	196000.00	Popok	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0928-72c8-9eca-5d620ae7add0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-23	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	281000.00	Perawatan diri	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-092f-711a-be77-362db7e34502	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-25	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	120500.00	Buku	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0934-79df-875c-a408cc54cfd7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-11-14	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	131500.00	Apotek	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-093a-781c-8672-36908139a409	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	123500.00	Bioskop	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-093f-7395-8c9d-4fa3088522d7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0942-70b0-833c-99752d4d8cc1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-28	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	61000.00	Infak	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0944-7a93-883c-37877377969a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-16	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	28500.00	Infak	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-094b-720c-9a47-f3da24fa33b6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1534444.00	Pokok: KPR rumah	debt_payment	01a2d151-0949-79c2-8b50-9c8f95396ead	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-094d-7974-98ae-a622e73a65f7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2115556.00	Bunga: KPR rumah	debt_payment	01a2d151-0949-79c2-8b50-9c8f95396ead	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0954-79e7-b757-26486b3e7f5f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-20	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	119082.00	Pokok: Cicilan laptop	debt_payment	01a2d151-0953-7251-84ae-16c2d445c3f8	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0956-7e7e-8e98-43916a759264	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-20	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2405.00	Bunga: Cicilan laptop	debt_payment	01a2d151-0953-7251-84ae-16c2d445c3f8	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-095e-7cd4-ac9d-38bebb58d331	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-12	capital_in	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	300000.00	Pokok: Pinjaman saudara	debt_payment	01a2d151-095d-7276-aecc-5569e951fa2a	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0962-752f-a46a-67f820848286	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-11	expense	01a2d150-faea-77f7-a15a-17210cb000ae	\N	01a2d150-f850-72c1-aec5-5fc4d45cba69	01a2d150-f823-7aac-8d3f-57d026f1c3b2	900000.00	Kipas dan rak dapur	\N	\N	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-096b-7799-b493-afb501f1e7bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1000000.08	Beli Reksa dana indeks	investment_trade	01a2d151-0966-793f-a8e5-bb512294cbb2	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0977-7410-b18a-28d289f558b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-09	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	555500.00	Beli Tabungan Emas (Tring)	investment_trade	01a2d151-0972-7bdb-9878-fafa3079f92d	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-09a5-7fc6-91b2-326536cfd610	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-09b0-7326-8f2b-eb359bcd6210	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-09bb-7126-bc18-e276b0af9f38	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-09c7-70f9-ba1b-61866c21f031	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-09d3-7f58-94de-d9d9afbb8a5c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-11-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-11-30 00:00:00	2026-11-30 00:00:00
01a2d151-0a06-734b-ad61-be76a84cbfcb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a0a-7522-bad8-cda3a45342b6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d151-0a06-734b-ad61-be76a84cbfcb	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a0c-7f58-8dad-0514072b7c91	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-02	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a11-77ca-afbe-6fffad3ec58c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-02	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d151-0a0c-7f58-8dad-0514072b7c91	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a14-7a35-b108-9ca975b2ea17	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-03	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a19-725e-b6dd-33326a05182a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-04	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a1d-7897-bbac-58a23fdcced5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-15	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a21-71d7-8955-cfcc83977086	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-26	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	68500.00	Ikan dan ayam	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a27-7bf3-bd64-bec0f4ad0d24	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-20	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	63000.00	Pasar	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a2d-7ba5-89fa-c3e9e5934c5e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-25	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	137000.00	Ikan dan ayam	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a32-7c6e-9a27-f60f61e52c72	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-22	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	149000.00	Sayur dan buah	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a38-79b6-8f4e-5418cff750b6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-26	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	121000.00	Ikan dan ayam	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a3f-7049-a50d-04a2b73afbdf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-17	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	60500.00	Sayur dan buah	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a43-7cb4-aacc-b2ea126634c3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-13	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	298000.00	Belanja mingguan	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a48-7c76-8723-5292c3626233	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-27	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	334000.00	Beras dan minyak	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a4d-77fb-89fa-4ef89988f3d2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-02	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	35500.00	Makan siang	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a52-78c8-aaf7-e1c2752ee596	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-12	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	41000.00	Sarapan	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a55-7be7-8803-32ff4bff5c87	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-27	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	38500.00	Makan siang	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a59-70e9-b72e-fc0e54e97e6b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-15	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	20500.00	Sarapan	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a5c-7985-96e1-b3dbd3f47e3a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-19	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	39000.00	Makan siang	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a5f-7d47-9820-aba142c4ebad	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-10	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	29500.00	Sarapan	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a63-7333-9930-a9060dc99296	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-22	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	27000.00	Kopi	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a66-761c-bba3-fe7a22dfda2d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	35500.00	Kopi	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a69-73ae-aac9-ec16fe720a36	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	34500.00	Camilan	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a6c-7414-a2e0-5a1d7f75c881	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-19	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	241500.00	Makan bersama keluarga	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a6f-7353-ab23-01cec74a94c1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-06	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	284500.00	Makan bersama keluarga	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a72-70c4-8cba-903932f262c1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-07	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	33500.00	Bensin	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a74-7b5c-862f-b1b36191b52b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-04	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	53500.00	Bensin	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a77-7774-8387-03a627f8ee45	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-11	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	50000.00	Bensin	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a7a-73ca-8211-c67dbef85334	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-05	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	43000.00	Bensin	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a7c-7e49-a000-3a24ccd4daf4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-25	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	7500.00	Tol	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a7f-7a04-a0bf-97e87825e77b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-26	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	5500.00	Parkir	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a82-772b-bc87-ae9165a81ba1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-15	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	12500.00	Tol	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a85-7e9b-84f4-c3ffdd312f45	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-20	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	49000.00	Bekal	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a8a-7ac8-9d8b-dd51bc57bf8f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-07	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	26000.00	Uang saku	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a8f-73d7-a0bc-bef62ceeb09a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-21	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	28000.00	Uang saku	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a94-70f5-9714-6810d2658d85	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-22	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	44500.00	Bekal	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a98-7bb2-9f10-64fdd235feb5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-25	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0a9e-72f9-bab9-aecafe51cb51	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-09	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	209500.00	Popok	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0aa2-7e41-bf59-e592a1da5b88	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-08	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	276000.00	Popok	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0aa7-7839-b8de-434c9117a163	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-01	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	146000.00	Perawatan diri	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0aac-7218-999e-45ac98230f1d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-26	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	91500.00	Futsal	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0ab1-778d-bd89-eab16debe41f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2026-12-21	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	123000.00	Apotek	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0ab6-78b4-9c38-672606feea57	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-24	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	107500.00	Bioskop	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0abb-7872-abc3-a7c7302705c6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-22	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0abe-7af1-b58c-176d7dadf811	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-17	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	24000.00	Infak	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0ac1-77ca-ab85-870fefd346ed	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-09	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	61500.00	Infak	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0ac5-7126-9a71-866efc46bce4	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-18	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-7a4d-8a69-7f677d44f4ba	\N	2750000.00	Proyek sampingan	\N	\N	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0acc-7774-83ff-f2f87c7db4bf	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-10	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1545313.00	Pokok: KPR rumah	debt_payment	01a2d151-0aca-7cac-a40d-2ca69179d161	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0acf-72f5-9281-636335a97f27	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-10	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2104687.00	Bunga: KPR rumah	debt_payment	01a2d151-0aca-7cac-a40d-2ca69179d161	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0ad9-7fa9-8ace-38363a7de9f9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-05	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-faea-77f7-a15a-17210cb000ae	\N	\N	300000.00	Bayar SPayLater: Kipas dan rak dapur	credit_payment	01a2d151-0ad8-7035-a1ce-f0365af40909	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0adc-7aed-aeb6-da56f501ae62	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85e-73a9-ac02-024f96212075	\N	26550.00	Bunga SPayLater: Kipas dan rak dapur	credit_payment	01a2d151-0ad8-7035-a1ce-f0365af40909	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0ae5-78bc-b490-9a5994c176b8	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-06	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	999999.96	Beli Reksa dana indeks	investment_trade	01a2d151-0adf-7ba9-9eab-ca8f488cb74f	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0aee-7d33-9fb8-e8dff095f4d2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-20	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-7aad-adba-d901a3bf619d	\N	42000.00	Dividen PT Contoh Tbk	investment_trade	01a2d151-0aec-7153-96ab-83d2261e581e	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b1e-7970-aa35-5fa493d3d17a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b28-79ef-b648-83599b986031	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-03	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7781-8c5c-84d6a5f260c9	01a2d150-f829-7210-8f49-f8f2035f8390	1250000.00	Uang sekolah anak 1	recurring	01a2d150-fafb-7e6e-b8da-5ca451343bc0	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b32-745a-bebd-03eab90009c0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-04	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-7bc4-bb47-d509bb10a780	01a2d150-f82a-7799-b6c7-502c01f96cd8	900000.00	Daycare anak 2	recurring	01a2d150-fafd-77d2-94e4-375b54045aa6	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b3c-78ac-afd0-0c1a092d9e17	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-70cc-bf21-c47ae3fdb0f3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	685000.00	Listrik	recurring	01a2d150-faf8-7bce-942b-b6a337f63c5a	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b47-742d-b33c-5add73263bdd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2026-12-08	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f850-719e-9b92-ea172b225bc3	01a2d150-f823-7aac-8d3f-57d026f1c3b2	375000.00	Internet rumah	recurring	01a2d150-fafa-73ba-843f-796008ff333c	2026-12-31 00:00:00	2026-12-31 00:00:00
01a2d151-0b72-785e-bb16-5c3ede76b03c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	\N	2600000.00	Uang belanja	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b76-78cc-94ba-c8be42bd8d88	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	2500.00	Biaya admin transfer	transaction	01a2d151-0b72-785e-bb16-5c3ede76b03c	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b79-7553-8df8-9f1d148aab6d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	\N	800000.00	Isi saldo e-wallet	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b7d-7568-8285-8771004573fe	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85d-7456-95ec-eb373dd21f29	\N	1000.00	Biaya admin transfer	transaction	01a2d151-0b79-7553-8df8-9f1d148aab6d	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b80-70b0-904c-f9115186ac68	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	350000.00	Tarik tunai	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b83-789f-865a-c1fc89d015ac	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae8-708f-af48-4d260ecc0ba6	\N	\N	1500000.00	Menabung	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b87-72d0-ac3f-47e436c3ddc9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-fae9-7547-8bc6-f557d3858094	\N	\N	750000.00	Bayar kartu kredit	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b8a-7195-acda-f627aa3dee5e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	146000.00	Sayur dan buah	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b8f-7bfb-acd5-a81f481c988e	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	51000.00	Pasar	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b95-706e-a8cf-c59dfe07cb3d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	47000.00	Sayur dan buah	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b9a-751e-968c-57c8e36d5db6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	46500.00	Ikan dan ayam	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0b9f-77c2-8844-6ed72f9f987d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	61500.00	Ikan dan ayam	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0ba4-787e-aff7-3a51a2ddf112	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d7e-8491-c21cb3dfe3c1	01a2d150-f823-7aac-8d3f-57d026f1c3b2	90000.00	Sayur dan buah	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0baa-73a5-b9b3-54fee669358f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	305500.00	Belanja mingguan	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0baf-752b-984c-c1116033b8a1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f84f-7d4f-af96-1bde7811f65a	01a2d150-f823-7aac-8d3f-57d026f1c3b2	220000.00	Belanja mingguan	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bb4-7126-83de-a6a286529696	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	30500.00	Makan siang	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bb8-78f1-b4e1-b6b251197df1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	44500.00	Makan siang	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bbb-76a3-9cab-20de9b666fa3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	41500.00	Makan siang	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bbe-725a-b57a-9248116ce606	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	22500.00	Makan siang	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bc0-7c35-b255-dadcf4f8b7ae	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	34500.00	Makan siang	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bc3-7876-9f8d-2510aa06acf3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f826-7a97-a1aa-38612c3c7879	18500.00	Sarapan	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bc6-7353-9a62-875ecbeea935	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	35500.00	Kopi	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bc9-7516-b3b3-5fa04429c7b7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	28000.00	Camilan	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bcc-734b-8400-87304b94d752	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	01a2d150-f826-7a97-a1aa-38612c3c7879	24500.00	Kopi	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bcf-70cc-abe8-a41b5d736c43	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	205500.00	Makan bersama keluarga	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bd2-7031-864d-dc6d6c1eee27	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-702d-b784-521d6e90f116	01a2d150-f823-7aac-8d3f-57d026f1c3b2	288500.00	Makan bersama keluarga	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bd4-7a8f-8e76-ffe7d3ef804d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	53000.00	Bensin	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bd7-761c-90bf-ad5c32c9b347	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	34500.00	Bensin	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bda-73ef-80d8-e2cf33fa53fc	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	51000.00	Bensin	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bdd-71f7-a175-7e315b09eafd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-7360-a912-6793b4652c64	01a2d150-f826-7a97-a1aa-38612c3c7879	51500.00	Bensin	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0be0-7451-9d8f-87b591f867f3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	13500.00	Parkir	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0be3-71ef-8baa-9b67937697f6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	3500.00	Tol	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0be5-7e6e-8c26-32399feb8c03	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-7393-bf80-2f526da555c3	01a2d150-f826-7a97-a1aa-38612c3c7879	12500.00	Tol	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0be8-7d2b-9a01-eca156852066	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	38000.00	Bekal	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bee-70b4-92c8-c358e869aea6	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	43000.00	Bekal	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bf2-79ae-bf26-ce2295a4a069	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	25500.00	Bekal	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bf7-774b-a252-95618cf15e51	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f850-787f-85a1-4ed0221c2974	01a2d150-f829-7210-8f49-f8f2035f8390	27000.00	Bekal	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0bfc-71b6-a176-8a5e944df7d0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-784f-9369-6f46763d769b	01a2d150-f829-7210-8f49-f8f2035f8390	250000.00	Les renang	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c00-7a72-a56b-a3e734fa3f67	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	223500.00	Popok	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c06-73f7-835c-030b4482a544	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7bf4-afd9-4825b42ba59f	01a2d150-f82a-7799-b6c7-502c01f96cd8	140000.00	Popok	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c0b-7368-88f7-f6c54b8f237c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae9-7547-8bc6-f557d3858094	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	171000.00	Perawatan diri	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c0f-75a9-ab4c-46e791f1b4b1	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	52500.00	Futsal	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c13-7b78-a394-7636edf21fb7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	\N	2027-01-01	expense	01a2d150-fae5-7dae-9cc4-f7553ece12c3	\N	01a2d150-f850-7df3-92f7-c763039d818f	01a2d150-f823-7aac-8d3f-57d026f1c3b2	123500.00	Apotek	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c18-7841-b2cf-ddce27de1b50	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae6-7da5-8bb7-a2e93f376839	\N	01a2d150-f851-70de-9594-0d0e91ee56be	01a2d150-f823-7aac-8d3f-57d026f1c3b2	157500.00	Bioskop	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c1c-7b89-8143-bc31540542bd	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f851-703a-b0cd-916b16cb271d	01a2d150-f82b-7bb6-8589-32912507bbef	500000.00	Kiriman orang tua	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c1f-7316-8459-04eeaee15a06	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	72500.00	Infak	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c21-7a35-af08-c42debd5402c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-f860-7160-b3cc-45a626113557	\N	01a2d150-f851-7088-80fc-fb71fac0d6ca	01a2d150-f823-7aac-8d3f-57d026f1c3b2	42000.00	Infak	\N	\N	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c27-747a-bdb1-6c6136c1843c	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	1556259.00	Pokok: KPR rumah	debt_payment	01a2d151-0c25-7cd9-9862-b1350d85cccc	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c29-7716-84ba-d33160013380	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85c-73eb-8fd4-defe4137813c	\N	2093741.00	Bunga: KPR rumah	debt_payment	01a2d151-0c25-7cd9-9862-b1350d85cccc	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c32-7e04-a742-5874b7d9ab48	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-05	transfer	01a2d150-fae4-7960-9bd5-1a97af68047b	01a2d150-faea-77f7-a15a-17210cb000ae	\N	\N	300000.00	Bayar SPayLater: Kipas dan rak dapur	credit_payment	01a2d151-0c31-7591-8bb8-5ad127996e37	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c35-72bc-b496-4e124d2b4dbb	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-05	expense	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f85e-73a9-ac02-024f96212075	\N	26550.00	Bunga SPayLater: Kipas dan rak dapur	credit_payment	01a2d151-0c31-7591-8bb8-5ad127996e37	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c3c-744d-b971-c8a5c5c1db4f	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	capital_out	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	\N	\N	999999.94	Beli Reksa dana indeks	investment_trade	01a2d151-0c37-7aed-a57c-b10c55f7f22b	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0c69-7d60-b8e1-7046adcd4087	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	income	01a2d150-fae4-7960-9bd5-1a97af68047b	\N	01a2d150-f84f-75b8-96b4-368bd188e636	\N	16500000.00	Gaji bulanan	recurring	01a2d150-faf5-7610-864c-d50a9712702f	2027-01-01 00:00:00	2027-01-01 00:00:00
01a2d151-0ce0-7093-ac4c-0a2f512a3674	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2026-11-02	income	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f84f-7917-8859-9c45579333e7	01a2d150-f827-7ea7-871b-059faa48d3c5	1200000.00	Pesanan kue	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ce4-7fc6-ac34-c83ef96eb0f5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2026-11-05	expense	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	185000.00	Salon	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0ce9-7eed-b7a2-2ab3841145d0	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2026-11-08	expense	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f850-76ef-9191-4ee571cee230	01a2d150-f827-7ea7-871b-059faa48d3c5	200000.00	Arisan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cee-7839-a164-b74aa6c9a6f3	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2026-12-02	income	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f84f-7917-8859-9c45579333e7	01a2d150-f827-7ea7-871b-059faa48d3c5	1200000.00	Pesanan kue	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cf3-7a72-8261-c50e4eebfa74	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2026-12-05	expense	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	185000.00	Salon	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cf8-7e49-8080-70b473177285	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2026-12-08	expense	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f850-76ef-9191-4ee571cee230	01a2d150-f827-7ea7-871b-059faa48d3c5	200000.00	Arisan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0cfd-787e-bc05-45a2af8a4a01	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2027-01-01	income	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f84f-7917-8859-9c45579333e7	01a2d150-f827-7ea7-871b-059faa48d3c5	1200000.00	Pesanan kue	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d02-776c-bbea-3f155f9f1091	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2027-01-01	expense	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f850-768e-ab83-11638b358c54	01a2d150-f827-7ea7-871b-059faa48d3c5	185000.00	Salon	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d06-7fdf-9760-3b93a2c0a565	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f926-7a7a-bb9d-d1b560484471	01a2d150-f926-7a7a-bb9d-d1b560484471	2027-01-01	expense	01a2d151-0cda-701c-89ed-a4065be113d6	\N	01a2d150-f850-76ef-9191-4ee571cee230	01a2d150-f827-7ea7-871b-059faa48d3c5	200000.00	Arisan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d14-7aa3-b1f2-46cb3c6c4e2a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	2026-11-02	expense	01a2d151-0d0f-76b4-a407-5676d675ea21	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	95000.00	Sewa lapangan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d18-7d91-aee5-b6df9d07b9ce	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	2026-12-02	expense	01a2d151-0d0f-76b4-a407-5676d675ea21	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	95000.00	Sewa lapangan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d1d-73f3-99a9-a95ae11290ce	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	2027-01-01	expense	01a2d151-0d0f-76b4-a407-5676d675ea21	\N	01a2d150-f850-75ac-900c-3b76b2abeca5	01a2d150-f826-7a97-a1aa-38612c3c7879	95000.00	Sewa lapangan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d27-7ae1-a86d-5bfd80b1d004	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2026-11-02	income	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f84f-7bcd-8060-ec9d0d9dc928	\N	150000.00	Uang saku bulanan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d2c-70f9-8286-dd2d3a400832	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2026-11-05	expense	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	\N	35000.00	Jajan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d30-7ad9-af9e-98e9551d70ae	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2026-11-08	expense	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f850-79b0-b627-9824be874af9	01a2d150-f829-7210-8f49-f8f2035f8390	25000.00	Kartu mainan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d35-7753-8699-f54eaf96d4f7	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2026-12-02	income	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f84f-7bcd-8060-ec9d0d9dc928	\N	150000.00	Uang saku bulanan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d3a-7374-9d27-e62a543924c9	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2026-12-05	expense	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	\N	35000.00	Jajan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d3e-7beb-9673-7c4029f9327d	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2026-12-08	expense	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f850-79b0-b627-9824be874af9	01a2d150-f829-7210-8f49-f8f2035f8390	25000.00	Kartu mainan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d43-7872-9bd0-89900995d37a	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2027-01-01	income	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f84f-7bcd-8060-ec9d0d9dc928	\N	150000.00	Uang saku bulanan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d47-7e93-afe4-ad31f3aaae9b	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2027-01-01	expense	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f850-709c-97c1-b35e82e6c99e	\N	35000.00	Jajan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d4c-75ae-8326-1a74418493d2	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-fa00-732f-9d7b-45c8d7795f1a	01a2d150-fa00-732f-9d7b-45c8d7795f1a	2027-01-01	expense	01a2d151-0d22-7683-b912-3fd11688befe	\N	01a2d150-f850-79b0-b627-9824be874af9	01a2d150-f829-7210-8f49-f8f2035f8390	25000.00	Kartu mainan	\N	\N	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d56-7208-858e-34f169be5928	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	01a2d150-f7fe-7543-8e39-ec86d3ac5817	2027-01-01	capital_in	01a2d151-0d0f-76b4-a407-5676d675ea21	\N	\N	\N	100000.00	Isi dompet pribadi	private_transfer	01a2d151-0d56-701c-858e-34f1690c9bf7	2027-01-01 19:54:39	2027-01-01 19:54:39
01a2d151-0d57-7628-be33-98bb721ae2a5	01a2d150-f808-787c-a966-d28bd214f1dd	01a2d150-f7fe-7543-8e39-ec86d3ac5817	\N	2027-01-01	capital_out	01a2d150-f860-7160-b3cc-45a626113557	\N	\N	\N	100000.00	Dana ke rekening pribadi	private_transfer	01a2d151-0d56-701c-858e-34f1690c9bf7	2027-01-01 19:54:39	2027-01-01 19:54:39
\.


--
-- Data for Name: users; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.users (id, email, email_verified_at, password, two_factor_secret, two_factor_recovery_codes, two_factor_confirmed_at, remember_token, created_at, updated_at) FROM stdin;
01a2d150-f7fe-7543-8e39-ec86d3ac5817	demo@example.com	2027-01-01 19:54:34	$2y$12$eprhbJowL/nKfjS037rnMuSNuxkW/lI.fTGujfrFulW.47NMX4HU.	\N	\N	\N	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-f926-7a7a-bb9d-d1b560484471	istri@example.com	2027-01-01 19:54:34	$2y$12$nlqgNXsWe7/r2a9o3pb7h.xVv9ljHdlYcjzrBiAenjCsxXzqipJfq	\N	\N	\N	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-fa00-732f-9d7b-45c8d7795f1a	anak@example.com	2027-01-01 19:54:34	$2y$12$hxUdY.YcwRugiccTmoZ.SuOCy1w1B1fG9fjAa.i8ne1kVbjVefnM.	\N	\N	\N	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
01a2d150-facf-794f-a702-0b4af6bf1c54	kakek@example.com	2027-01-01 19:54:34	$2y$12$V4r/eoWkJCYwzesESapmNuePPV/HVDhSvYE1Ezh7/P301nhAbmIdC	\N	\N	\N	\N	2027-01-01 19:54:34	2027-01-01 19:54:34
\.


--
-- Name: failed_jobs_id_seq; Type: SEQUENCE SET; Schema: public; Owner: kollaruma_owner
--

SELECT pg_catalog.setval('public.failed_jobs_id_seq', 1, false);


--
-- Name: jobs_id_seq; Type: SEQUENCE SET; Schema: public; Owner: kollaruma_owner
--

SELECT pg_catalog.setval('public.jobs_id_seq', 1, false);


--
-- Name: migrations_id_seq; Type: SEQUENCE SET; Schema: public; Owner: kollaruma_owner
--

SELECT pg_catalog.setval('public.migrations_id_seq', 6, true);


--
-- Name: accounts accounts_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: accounts accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);


--
-- Name: asset_depreciations asset_depreciations_asset_id_sequence_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_depreciations
    ADD CONSTRAINT asset_depreciations_asset_id_sequence_unique UNIQUE (asset_id, sequence);


--
-- Name: asset_depreciations asset_depreciations_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_depreciations
    ADD CONSTRAINT asset_depreciations_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: asset_depreciations asset_depreciations_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_depreciations
    ADD CONSTRAINT asset_depreciations_pkey PRIMARY KEY (id);


--
-- Name: asset_valuations asset_valuations_asset_id_date_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_valuations
    ADD CONSTRAINT asset_valuations_asset_id_date_unique UNIQUE (asset_id, date);


--
-- Name: asset_valuations asset_valuations_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_valuations
    ADD CONSTRAINT asset_valuations_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: asset_valuations asset_valuations_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_valuations
    ADD CONSTRAINT asset_valuations_pkey PRIMARY KEY (id);


--
-- Name: assets assets_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.assets
    ADD CONSTRAINT assets_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: assets assets_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.assets
    ADD CONSTRAINT assets_pkey PRIMARY KEY (id);


--
-- Name: audit_logs audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_pkey PRIMARY KEY (id);


--
-- Name: beneficiaries beneficiaries_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.beneficiaries
    ADD CONSTRAINT beneficiaries_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: beneficiaries beneficiaries_household_id_name_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.beneficiaries
    ADD CONSTRAINT beneficiaries_household_id_name_unique UNIQUE (household_id, name);


--
-- Name: beneficiaries beneficiaries_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.beneficiaries
    ADD CONSTRAINT beneficiaries_pkey PRIMARY KEY (id);


--
-- Name: budgets budgets_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: budgets budgets_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_pkey PRIMARY KEY (id);


--
-- Name: cache_locks cache_locks_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.cache_locks
    ADD CONSTRAINT cache_locks_pkey PRIMARY KEY (key);


--
-- Name: cache cache_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.cache
    ADD CONSTRAINT cache_pkey PRIMARY KEY (key);


--
-- Name: categories categories_household_id_code_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_household_id_code_unique UNIQUE (household_id, code);


--
-- Name: categories categories_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: categories categories_household_id_system_key_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_household_id_system_key_unique UNIQUE (household_id, system_key);


--
-- Name: categories categories_household_id_type_parent_id_name_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_household_id_type_parent_id_name_unique UNIQUE (household_id, type, parent_id, name);


--
-- Name: categories categories_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);


--
-- Name: credit_payments credit_payments_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.credit_payments
    ADD CONSTRAINT credit_payments_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: credit_payments credit_payments_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.credit_payments
    ADD CONSTRAINT credit_payments_pkey PRIMARY KEY (id);


--
-- Name: debt_payments debt_payments_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debt_payments
    ADD CONSTRAINT debt_payments_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: debt_payments debt_payments_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debt_payments
    ADD CONSTRAINT debt_payments_pkey PRIMARY KEY (id);


--
-- Name: debts debts_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debts
    ADD CONSTRAINT debts_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: debts debts_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debts
    ADD CONSTRAINT debts_pkey PRIMARY KEY (id);


--
-- Name: default_role_permissions default_role_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.default_role_permissions
    ADD CONSTRAINT default_role_permissions_pkey PRIMARY KEY (role_key, permission);


--
-- Name: failed_jobs failed_jobs_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.failed_jobs
    ADD CONSTRAINT failed_jobs_pkey PRIMARY KEY (id);


--
-- Name: failed_jobs failed_jobs_uuid_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.failed_jobs
    ADD CONSTRAINT failed_jobs_uuid_unique UNIQUE (uuid);


--
-- Name: family_members family_members_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.family_members
    ADD CONSTRAINT family_members_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: family_members family_members_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.family_members
    ADD CONSTRAINT family_members_pkey PRIMARY KEY (id);


--
-- Name: financial_profiles financial_profiles_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.financial_profiles
    ADD CONSTRAINT financial_profiles_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: financial_profiles financial_profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.financial_profiles
    ADD CONSTRAINT financial_profiles_pkey PRIMARY KEY (id);


--
-- Name: goal_entries goal_entries_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goal_entries
    ADD CONSTRAINT goal_entries_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: goal_entries goal_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goal_entries
    ADD CONSTRAINT goal_entries_pkey PRIMARY KEY (id);


--
-- Name: goals goals_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goals
    ADD CONSTRAINT goals_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: goals goals_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goals
    ADD CONSTRAINT goals_pkey PRIMARY KEY (id);


--
-- Name: household_members household_members_household_id_user_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.household_members
    ADD CONSTRAINT household_members_household_id_user_id_unique UNIQUE (household_id, user_id);


--
-- Name: household_members household_members_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.household_members
    ADD CONSTRAINT household_members_pkey PRIMARY KEY (id);


--
-- Name: households households_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.households
    ADD CONSTRAINT households_pkey PRIMARY KEY (id);


--
-- Name: investment_prices investment_prices_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_prices
    ADD CONSTRAINT investment_prices_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: investment_prices investment_prices_investment_id_date_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_prices
    ADD CONSTRAINT investment_prices_investment_id_date_unique UNIQUE (investment_id, date);


--
-- Name: investment_prices investment_prices_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_prices
    ADD CONSTRAINT investment_prices_pkey PRIMARY KEY (id);


--
-- Name: investment_trades investment_trades_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_trades
    ADD CONSTRAINT investment_trades_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: investment_trades investment_trades_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_trades
    ADD CONSTRAINT investment_trades_pkey PRIMARY KEY (id);


--
-- Name: investments investments_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investments
    ADD CONSTRAINT investments_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: investments investments_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investments
    ADD CONSTRAINT investments_pkey PRIMARY KEY (id);


--
-- Name: invitations invitations_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT invitations_pkey PRIMARY KEY (id);


--
-- Name: invitations invitations_token_hash_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT invitations_token_hash_unique UNIQUE (token_hash);


--
-- Name: job_batches job_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.job_batches
    ADD CONSTRAINT job_batches_pkey PRIMARY KEY (id);


--
-- Name: jobs jobs_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.jobs
    ADD CONSTRAINT jobs_pkey PRIMARY KEY (id);


--
-- Name: ledger_accounts ledger_accounts_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.ledger_accounts
    ADD CONSTRAINT ledger_accounts_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: ledger_accounts ledger_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.ledger_accounts
    ADD CONSTRAINT ledger_accounts_pkey PRIMARY KEY (id);


--
-- Name: market_prices market_prices_kind_symbol_weight_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.market_prices
    ADD CONSTRAINT market_prices_kind_symbol_weight_unique UNIQUE (kind, symbol, weight);


--
-- Name: market_prices market_prices_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.market_prices
    ADD CONSTRAINT market_prices_pkey PRIMARY KEY (id);


--
-- Name: migrations migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.migrations
    ADD CONSTRAINT migrations_pkey PRIMARY KEY (id);


--
-- Name: net_worth_snapshots net_worth_snapshots_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.net_worth_snapshots
    ADD CONSTRAINT net_worth_snapshots_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: net_worth_snapshots net_worth_snapshots_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.net_worth_snapshots
    ADD CONSTRAINT net_worth_snapshots_pkey PRIMARY KEY (id);


--
-- Name: password_reset_tokens password_reset_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.password_reset_tokens
    ADD CONSTRAINT password_reset_tokens_pkey PRIMARY KEY (email);


--
-- Name: permissions permissions_key_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_key_unique UNIQUE (key);


--
-- Name: permissions permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.permissions
    ADD CONSTRAINT permissions_pkey PRIMARY KEY (id);


--
-- Name: plan_checks plan_checks_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.plan_checks
    ADD CONSTRAINT plan_checks_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: plan_checks plan_checks_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.plan_checks
    ADD CONSTRAINT plan_checks_pkey PRIMARY KEY (id);


--
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);


--
-- Name: recurring_transactions recurring_transactions_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: recurring_transactions recurring_transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_pkey PRIMARY KEY (id);


--
-- Name: role_permissions role_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_pkey PRIMARY KEY (id);


--
-- Name: role_permissions role_permissions_role_id_permission_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_role_id_permission_id_unique UNIQUE (role_id, permission_id);


--
-- Name: roles roles_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: roles roles_household_id_key_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_household_id_key_unique UNIQUE (household_id, key);


--
-- Name: roles roles_household_id_name_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_household_id_name_unique UNIQUE (household_id, name);


--
-- Name: roles roles_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (id);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (id);


--
-- Name: transactions transactions_household_id_id_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_household_id_id_unique UNIQUE (household_id, id);


--
-- Name: transactions transactions_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_pkey PRIMARY KEY (id);


--
-- Name: users users_email_unique; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_unique UNIQUE (email);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: accounts_name_unique; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE UNIQUE INDEX accounts_name_unique ON public.accounts USING btree (household_id, private_to, name) NULLS NOT DISTINCT;


--
-- Name: accounts_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX accounts_private_to_index ON public.accounts USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: asset_depreciations_asset_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX asset_depreciations_asset_id_index ON public.asset_depreciations USING btree (asset_id);


--
-- Name: asset_valuations_asset_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX asset_valuations_asset_id_index ON public.asset_valuations USING btree (asset_id);


--
-- Name: assets_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX assets_account_id_index ON public.assets USING btree (account_id);


--
-- Name: assets_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX assets_private_to_index ON public.assets USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: audit_logs_household_id_created_at_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX audit_logs_household_id_created_at_index ON public.audit_logs USING btree (household_id, created_at);


--
-- Name: budgets_category_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX budgets_category_id_index ON public.budgets USING btree (category_id);


--
-- Name: budgets_period_unique; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE UNIQUE INDEX budgets_period_unique ON public.budgets USING btree (household_id, private_to, category_id, period) NULLS NOT DISTINCT;


--
-- Name: budgets_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX budgets_private_to_index ON public.budgets USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: cache_expiration_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX cache_expiration_index ON public.cache USING btree (expiration);


--
-- Name: cache_locks_expiration_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX cache_locks_expiration_index ON public.cache_locks USING btree (expiration);


--
-- Name: categories_beneficiary_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX categories_beneficiary_id_index ON public.categories USING btree (beneficiary_id);


--
-- Name: categories_parent_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX categories_parent_id_index ON public.categories USING btree (parent_id);


--
-- Name: credit_payments_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX credit_payments_account_id_index ON public.credit_payments USING btree (account_id);


--
-- Name: credit_payments_from_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX credit_payments_from_account_id_index ON public.credit_payments USING btree (from_account_id);


--
-- Name: credit_payments_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX credit_payments_private_to_index ON public.credit_payments USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: credit_payments_transaction_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX credit_payments_transaction_id_index ON public.credit_payments USING btree (transaction_id);


--
-- Name: debt_payments_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX debt_payments_account_id_index ON public.debt_payments USING btree (account_id);


--
-- Name: debt_payments_debt_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX debt_payments_debt_id_index ON public.debt_payments USING btree (debt_id);


--
-- Name: debts_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX debts_account_id_index ON public.debts USING btree (account_id);


--
-- Name: debts_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX debts_private_to_index ON public.debts USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: failed_jobs_connection_queue_failed_at_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX failed_jobs_connection_queue_failed_at_index ON public.failed_jobs USING btree (connection, queue, failed_at);


--
-- Name: family_members_beneficiary_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX family_members_beneficiary_id_index ON public.family_members USING btree (beneficiary_id);


--
-- Name: financial_profiles_book_unique; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE UNIQUE INDEX financial_profiles_book_unique ON public.financial_profiles USING btree (household_id, private_to) NULLS NOT DISTINCT;


--
-- Name: financial_profiles_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX financial_profiles_private_to_index ON public.financial_profiles USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: goal_entries_goal_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX goal_entries_goal_id_index ON public.goal_entries USING btree (goal_id);


--
-- Name: goals_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX goals_private_to_index ON public.goals USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: investment_prices_investment_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX investment_prices_investment_id_index ON public.investment_prices USING btree (investment_id);


--
-- Name: investment_trades_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX investment_trades_account_id_index ON public.investment_trades USING btree (account_id);


--
-- Name: investment_trades_investment_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX investment_trades_investment_id_index ON public.investment_trades USING btree (investment_id);


--
-- Name: investments_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX investments_private_to_index ON public.investments USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: invitations_household_id_email_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX invitations_household_id_email_index ON public.invitations USING btree (household_id, email);


--
-- Name: jobs_queue_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX jobs_queue_index ON public.jobs USING btree (queue);


--
-- Name: ledger_accounts_code_unique; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE UNIQUE INDEX ledger_accounts_code_unique ON public.ledger_accounts USING btree (household_id, private_to, code) NULLS NOT DISTINCT;


--
-- Name: ledger_accounts_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX ledger_accounts_private_to_index ON public.ledger_accounts USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: net_worth_snapshots_period_unique; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE UNIQUE INDEX net_worth_snapshots_period_unique ON public.net_worth_snapshots USING btree (household_id, private_to, period) NULLS NOT DISTINCT;


--
-- Name: net_worth_snapshots_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX net_worth_snapshots_private_to_index ON public.net_worth_snapshots USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: one_household_per_user; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE UNIQUE INDEX one_household_per_user ON public.household_members USING btree (user_id) WHERE ((status)::text <> 'removed'::text);


--
-- Name: plan_checks_key_unique; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE UNIQUE INDEX plan_checks_key_unique ON public.plan_checks USING btree (household_id, private_to, key) NULLS NOT DISTINCT;


--
-- Name: plan_checks_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX plan_checks_private_to_index ON public.plan_checks USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: recurring_transactions_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX recurring_transactions_account_id_index ON public.recurring_transactions USING btree (account_id);


--
-- Name: recurring_transactions_beneficiary_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX recurring_transactions_beneficiary_id_index ON public.recurring_transactions USING btree (beneficiary_id);


--
-- Name: recurring_transactions_category_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX recurring_transactions_category_id_index ON public.recurring_transactions USING btree (category_id);


--
-- Name: recurring_transactions_is_active_next_date_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX recurring_transactions_is_active_next_date_index ON public.recurring_transactions USING btree (is_active, next_date);


--
-- Name: recurring_transactions_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX recurring_transactions_private_to_index ON public.recurring_transactions USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: recurring_transactions_to_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX recurring_transactions_to_account_id_index ON public.recurring_transactions USING btree (to_account_id);


--
-- Name: role_permissions_household_id_role_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX role_permissions_household_id_role_id_index ON public.role_permissions USING btree (household_id, role_id);


--
-- Name: sessions_last_activity_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX sessions_last_activity_index ON public.sessions USING btree (last_activity);


--
-- Name: sessions_user_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX sessions_user_id_index ON public.sessions USING btree (user_id);


--
-- Name: transactions_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX transactions_account_id_index ON public.transactions USING btree (account_id);


--
-- Name: transactions_beneficiary_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX transactions_beneficiary_id_index ON public.transactions USING btree (beneficiary_id);


--
-- Name: transactions_category_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX transactions_category_id_index ON public.transactions USING btree (category_id);


--
-- Name: transactions_household_id_date_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX transactions_household_id_date_index ON public.transactions USING btree (household_id, date);


--
-- Name: transactions_household_id_type_date_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX transactions_household_id_type_date_index ON public.transactions USING btree (household_id, type, date);


--
-- Name: transactions_private_to_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX transactions_private_to_index ON public.transactions USING btree (private_to) WHERE (private_to IS NOT NULL);


--
-- Name: transactions_source_type_source_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX transactions_source_type_source_id_index ON public.transactions USING btree (source_type, source_id);


--
-- Name: transactions_to_account_id_index; Type: INDEX; Schema: public; Owner: kollaruma_owner
--

CREATE INDEX transactions_to_account_id_index ON public.transactions USING btree (to_account_id);


--
-- Name: accounts audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.accounts FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: assets audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.assets FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: beneficiaries audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.beneficiaries FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: budgets audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.budgets FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: categories audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.categories FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: credit_payments audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.credit_payments FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: debts audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.debts FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: family_members audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.family_members FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: goals audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.goals FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: household_members audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.household_members FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: investments audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.investments FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: invitations audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.invitations FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: ledger_accounts audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.ledger_accounts FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: recurring_transactions audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.recurring_transactions FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: role_permissions audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.role_permissions FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: roles audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.roles FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: transactions audit; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER audit AFTER INSERT OR DELETE OR UPDATE ON public.transactions FOR EACH ROW EXECUTE FUNCTION app.audit();


--
-- Name: invitations guard_invitation; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER guard_invitation BEFORE INSERT OR UPDATE ON public.invitations FOR EACH ROW EXECUTE FUNCTION app.guard_invitation();


--
-- Name: household_members guard_member; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER guard_member BEFORE UPDATE ON public.household_members FOR EACH ROW EXECUTE FUNCTION app.guard_member();


--
-- Name: role_permissions guard_role_permission; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER guard_role_permission BEFORE INSERT OR DELETE OR UPDATE ON public.role_permissions FOR EACH ROW EXECUTE FUNCTION app.guard_role_permission();


--
-- Name: household_members keep_an_owner; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER keep_an_owner AFTER DELETE OR UPDATE ON public.household_members FOR EACH ROW EXECUTE FUNCTION app.keep_an_owner();


--
-- Name: accounts lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.accounts FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: asset_depreciations lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.asset_depreciations FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: asset_valuations lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.asset_valuations FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: assets lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.assets FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: beneficiaries lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.beneficiaries FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: budgets lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.budgets FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: categories lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.categories FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: credit_payments lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.credit_payments FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: debt_payments lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.debt_payments FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: debts lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.debts FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: family_members lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.family_members FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: financial_profiles lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.financial_profiles FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: goal_entries lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.goal_entries FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: goals lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.goals FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: investment_prices lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.investment_prices FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: investment_trades lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.investment_trades FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: investments lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.investments FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: ledger_accounts lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.ledger_accounts FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: net_worth_snapshots lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.net_worth_snapshots FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: plan_checks lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.plan_checks FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: recurring_transactions lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.recurring_transactions FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: transactions lock_identity; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER lock_identity BEFORE UPDATE ON public.transactions FOR EACH ROW EXECUTE FUNCTION app.lock_identity();


--
-- Name: assets same_book; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER same_book BEFORE INSERT OR UPDATE OF account_id ON public.assets FOR EACH ROW EXECUTE FUNCTION app.same_book('-', '-', 'account_id');


--
-- Name: credit_payments same_book; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER same_book BEFORE INSERT OR UPDATE OF account_id, from_account_id ON public.credit_payments FOR EACH ROW EXECUTE FUNCTION app.same_book('-', '-', 'account_id', 'from_account_id');


--
-- Name: debt_payments same_book; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER same_book BEFORE INSERT OR UPDATE OF debt_id, account_id ON public.debt_payments FOR EACH ROW EXECUTE FUNCTION app.same_book('debts', 'debt_id', 'account_id');


--
-- Name: debts same_book; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER same_book BEFORE INSERT OR UPDATE OF account_id ON public.debts FOR EACH ROW EXECUTE FUNCTION app.same_book('-', '-', 'account_id');


--
-- Name: investment_trades same_book; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER same_book BEFORE INSERT OR UPDATE OF investment_id, account_id ON public.investment_trades FOR EACH ROW EXECUTE FUNCTION app.same_book('investments', 'investment_id', 'account_id');


--
-- Name: recurring_transactions same_book; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER same_book BEFORE INSERT OR UPDATE OF account_id, to_account_id ON public.recurring_transactions FOR EACH ROW EXECUTE FUNCTION app.same_book('-', '-', 'account_id', 'to_account_id');


--
-- Name: transactions same_book; Type: TRIGGER; Schema: public; Owner: kollaruma_owner
--

CREATE TRIGGER same_book BEFORE INSERT OR UPDATE OF account_id, to_account_id ON public.transactions FOR EACH ROW EXECUTE FUNCTION app.same_book('-', '-', 'account_id', 'to_account_id');


--
-- Name: accounts accounts_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: accounts accounts_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: accounts accounts_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.accounts
    ADD CONSTRAINT accounts_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: asset_depreciations asset_depreciations_asset_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_depreciations
    ADD CONSTRAINT asset_depreciations_asset_id_foreign FOREIGN KEY (household_id, asset_id) REFERENCES public.assets(household_id, id) ON DELETE CASCADE;


--
-- Name: asset_depreciations asset_depreciations_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_depreciations
    ADD CONSTRAINT asset_depreciations_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: asset_depreciations asset_depreciations_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_depreciations
    ADD CONSTRAINT asset_depreciations_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: asset_valuations asset_valuations_asset_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_valuations
    ADD CONSTRAINT asset_valuations_asset_id_foreign FOREIGN KEY (household_id, asset_id) REFERENCES public.assets(household_id, id) ON DELETE CASCADE;


--
-- Name: asset_valuations asset_valuations_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_valuations
    ADD CONSTRAINT asset_valuations_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: asset_valuations asset_valuations_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.asset_valuations
    ADD CONSTRAINT asset_valuations_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: assets assets_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.assets
    ADD CONSTRAINT assets_account_id_foreign FOREIGN KEY (household_id, account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: assets assets_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.assets
    ADD CONSTRAINT assets_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: assets assets_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.assets
    ADD CONSTRAINT assets_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: assets assets_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.assets
    ADD CONSTRAINT assets_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: audit_logs audit_logs_actor_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_actor_id_foreign FOREIGN KEY (actor_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: audit_logs audit_logs_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: audit_logs audit_logs_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: beneficiaries beneficiaries_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.beneficiaries
    ADD CONSTRAINT beneficiaries_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: beneficiaries beneficiaries_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.beneficiaries
    ADD CONSTRAINT beneficiaries_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: budgets budgets_category_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_category_id_foreign FOREIGN KEY (household_id, category_id) REFERENCES public.categories(household_id, id) ON DELETE CASCADE;


--
-- Name: budgets budgets_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: budgets budgets_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: budgets budgets_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: categories categories_beneficiary_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_beneficiary_id_foreign FOREIGN KEY (household_id, beneficiary_id) REFERENCES public.beneficiaries(household_id, id) ON DELETE SET NULL (beneficiary_id);


--
-- Name: categories categories_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: categories categories_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: categories categories_parent_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_parent_id_foreign FOREIGN KEY (household_id, parent_id) REFERENCES public.categories(household_id, id);


--
-- Name: credit_payments credit_payments_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.credit_payments
    ADD CONSTRAINT credit_payments_account_id_foreign FOREIGN KEY (household_id, account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: credit_payments credit_payments_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.credit_payments
    ADD CONSTRAINT credit_payments_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: credit_payments credit_payments_from_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.credit_payments
    ADD CONSTRAINT credit_payments_from_account_id_foreign FOREIGN KEY (household_id, from_account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: credit_payments credit_payments_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.credit_payments
    ADD CONSTRAINT credit_payments_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: credit_payments credit_payments_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.credit_payments
    ADD CONSTRAINT credit_payments_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: credit_payments credit_payments_transaction_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.credit_payments
    ADD CONSTRAINT credit_payments_transaction_id_foreign FOREIGN KEY (household_id, transaction_id) REFERENCES public.transactions(household_id, id) ON DELETE SET NULL (transaction_id);


--
-- Name: debt_payments debt_payments_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debt_payments
    ADD CONSTRAINT debt_payments_account_id_foreign FOREIGN KEY (household_id, account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: debt_payments debt_payments_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debt_payments
    ADD CONSTRAINT debt_payments_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: debt_payments debt_payments_debt_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debt_payments
    ADD CONSTRAINT debt_payments_debt_id_foreign FOREIGN KEY (household_id, debt_id) REFERENCES public.debts(household_id, id) ON DELETE CASCADE;


--
-- Name: debt_payments debt_payments_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debt_payments
    ADD CONSTRAINT debt_payments_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: debts debts_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debts
    ADD CONSTRAINT debts_account_id_foreign FOREIGN KEY (household_id, account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: debts debts_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debts
    ADD CONSTRAINT debts_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: debts debts_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debts
    ADD CONSTRAINT debts_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: debts debts_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.debts
    ADD CONSTRAINT debts_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: default_role_permissions default_role_permissions_permission_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.default_role_permissions
    ADD CONSTRAINT default_role_permissions_permission_foreign FOREIGN KEY (permission) REFERENCES public.permissions(key);


--
-- Name: family_members family_members_beneficiary_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.family_members
    ADD CONSTRAINT family_members_beneficiary_id_foreign FOREIGN KEY (household_id, beneficiary_id) REFERENCES public.beneficiaries(household_id, id) ON DELETE SET NULL (beneficiary_id);


--
-- Name: family_members family_members_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.family_members
    ADD CONSTRAINT family_members_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: family_members family_members_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.family_members
    ADD CONSTRAINT family_members_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: financial_profiles financial_profiles_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.financial_profiles
    ADD CONSTRAINT financial_profiles_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: financial_profiles financial_profiles_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.financial_profiles
    ADD CONSTRAINT financial_profiles_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: financial_profiles financial_profiles_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.financial_profiles
    ADD CONSTRAINT financial_profiles_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: goal_entries goal_entries_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goal_entries
    ADD CONSTRAINT goal_entries_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: goal_entries goal_entries_goal_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goal_entries
    ADD CONSTRAINT goal_entries_goal_id_foreign FOREIGN KEY (household_id, goal_id) REFERENCES public.goals(household_id, id) ON DELETE CASCADE;


--
-- Name: goal_entries goal_entries_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goal_entries
    ADD CONSTRAINT goal_entries_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: goals goals_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goals
    ADD CONSTRAINT goals_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: goals goals_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goals
    ADD CONSTRAINT goals_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: goals goals_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.goals
    ADD CONSTRAINT goals_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: household_members household_members_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.household_members
    ADD CONSTRAINT household_members_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: household_members household_members_role; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.household_members
    ADD CONSTRAINT household_members_role FOREIGN KEY (household_id, role_id) REFERENCES public.roles(household_id, id) DEFERRABLE;


--
-- Name: household_members household_members_user_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.household_members
    ADD CONSTRAINT household_members_user_id_foreign FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: investment_prices investment_prices_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_prices
    ADD CONSTRAINT investment_prices_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: investment_prices investment_prices_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_prices
    ADD CONSTRAINT investment_prices_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: investment_prices investment_prices_investment_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_prices
    ADD CONSTRAINT investment_prices_investment_id_foreign FOREIGN KEY (household_id, investment_id) REFERENCES public.investments(household_id, id) ON DELETE CASCADE;


--
-- Name: investment_trades investment_trades_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_trades
    ADD CONSTRAINT investment_trades_account_id_foreign FOREIGN KEY (household_id, account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: investment_trades investment_trades_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_trades
    ADD CONSTRAINT investment_trades_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: investment_trades investment_trades_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_trades
    ADD CONSTRAINT investment_trades_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: investment_trades investment_trades_investment_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investment_trades
    ADD CONSTRAINT investment_trades_investment_id_foreign FOREIGN KEY (household_id, investment_id) REFERENCES public.investments(household_id, id) ON DELETE CASCADE;


--
-- Name: investments investments_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investments
    ADD CONSTRAINT investments_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: investments investments_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investments
    ADD CONSTRAINT investments_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: investments investments_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.investments
    ADD CONSTRAINT investments_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: invitations invitations_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT invitations_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: invitations invitations_household_id_role_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT invitations_household_id_role_id_foreign FOREIGN KEY (household_id, role_id) REFERENCES public.roles(household_id, id) ON DELETE CASCADE;


--
-- Name: invitations invitations_invited_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT invitations_invited_by_foreign FOREIGN KEY (invited_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: ledger_accounts ledger_accounts_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.ledger_accounts
    ADD CONSTRAINT ledger_accounts_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: ledger_accounts ledger_accounts_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.ledger_accounts
    ADD CONSTRAINT ledger_accounts_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: ledger_accounts ledger_accounts_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.ledger_accounts
    ADD CONSTRAINT ledger_accounts_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: net_worth_snapshots net_worth_snapshots_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.net_worth_snapshots
    ADD CONSTRAINT net_worth_snapshots_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: net_worth_snapshots net_worth_snapshots_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.net_worth_snapshots
    ADD CONSTRAINT net_worth_snapshots_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: net_worth_snapshots net_worth_snapshots_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.net_worth_snapshots
    ADD CONSTRAINT net_worth_snapshots_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: plan_checks plan_checks_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.plan_checks
    ADD CONSTRAINT plan_checks_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: plan_checks plan_checks_done_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.plan_checks
    ADD CONSTRAINT plan_checks_done_by_foreign FOREIGN KEY (done_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: plan_checks plan_checks_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.plan_checks
    ADD CONSTRAINT plan_checks_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: plan_checks plan_checks_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.plan_checks
    ADD CONSTRAINT plan_checks_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: profiles profiles_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_id_foreign FOREIGN KEY (id) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: recurring_transactions recurring_transactions_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_account_id_foreign FOREIGN KEY (household_id, account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: recurring_transactions recurring_transactions_beneficiary_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_beneficiary_id_foreign FOREIGN KEY (household_id, beneficiary_id) REFERENCES public.beneficiaries(household_id, id) ON DELETE SET NULL (beneficiary_id);


--
-- Name: recurring_transactions recurring_transactions_category_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_category_id_foreign FOREIGN KEY (household_id, category_id) REFERENCES public.categories(household_id, id);


--
-- Name: recurring_transactions recurring_transactions_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: recurring_transactions recurring_transactions_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: recurring_transactions recurring_transactions_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: recurring_transactions recurring_transactions_to_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.recurring_transactions
    ADD CONSTRAINT recurring_transactions_to_account_id_foreign FOREIGN KEY (household_id, to_account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: role_permissions role_permissions_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: role_permissions role_permissions_household_id_role_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_household_id_role_id_foreign FOREIGN KEY (household_id, role_id) REFERENCES public.roles(household_id, id) ON DELETE CASCADE;


--
-- Name: role_permissions role_permissions_permission_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.role_permissions
    ADD CONSTRAINT role_permissions_permission_id_foreign FOREIGN KEY (permission_id) REFERENCES public.permissions(id) ON DELETE CASCADE;


--
-- Name: roles roles_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: transactions transactions_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_account_id_foreign FOREIGN KEY (household_id, account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: transactions transactions_beneficiary_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_beneficiary_id_foreign FOREIGN KEY (household_id, beneficiary_id) REFERENCES public.beneficiaries(household_id, id) ON DELETE SET NULL (beneficiary_id);


--
-- Name: transactions transactions_category_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_category_id_foreign FOREIGN KEY (household_id, category_id) REFERENCES public.categories(household_id, id);


--
-- Name: transactions transactions_created_by_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_created_by_foreign FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: transactions transactions_household_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_household_id_foreign FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;


--
-- Name: transactions transactions_private_to_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_private_to_foreign FOREIGN KEY (private_to) REFERENCES public.users(id) ON DELETE CASCADE;


--
-- Name: transactions transactions_to_account_id_foreign; Type: FK CONSTRAINT; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_to_account_id_foreign FOREIGN KEY (household_id, to_account_id) REFERENCES public.accounts(household_id, id);


--
-- Name: accounts; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.accounts ENABLE ROW LEVEL SECURITY;

--
-- Name: accounts app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.accounts FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: asset_depreciations app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.asset_depreciations FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (asset_id IN ( SELECT p.id
   FROM public.assets p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: asset_valuations app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.asset_valuations FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (asset_id IN ( SELECT p.id
   FROM public.assets p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: assets app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.assets FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('assets.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: beneficiaries app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.beneficiaries FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.delete'::text) AS lvl) = 2)));


--
-- Name: budgets app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.budgets FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: categories app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.categories FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.delete'::text) AS lvl) = 2)));


--
-- Name: credit_payments app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.credit_payments FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('transactions.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('transactions.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: debt_payments app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.debt_payments FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (debt_id IN ( SELECT p.id
   FROM public.debts p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: debts app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.debts FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('debts.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('debts.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('debts.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('debts.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: family_members app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.family_members FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.manage'::text) AS lvl) = 2)));


--
-- Name: financial_profiles app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.financial_profiles FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: goal_entries app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.goal_entries FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (goal_id IN ( SELECT p.id
   FROM public.goals p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: goals app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.goals FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('goals.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('goals.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('goals.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('goals.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: investment_prices app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.investment_prices FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (investment_id IN ( SELECT p.id
   FROM public.investments p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: investment_trades app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.investment_trades FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (investment_id IN ( SELECT p.id
   FROM public.investments p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: investments app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.investments FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('assets.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: ledger_accounts app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.ledger_accounts FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: net_worth_snapshots app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.net_worth_snapshots FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: plan_checks app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.plan_checks FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: recurring_transactions app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.recurring_transactions FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.delete'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.delete'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('transactions.delete'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('transactions.delete'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: role_permissions app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.role_permissions FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('roles.manage'::text) AS lvl) = 2)));


--
-- Name: roles app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.roles FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('roles.manage'::text) AS lvl) = 2) AND (NOT is_system)));


--
-- Name: transactions app_delete; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_delete ON public.transactions FOR DELETE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('debts.delete'::text) AS lvl), ( SELECT app.lvl('debts.update'::text) AS lvl))
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('assets.delete'::text) AS lvl), ( SELECT app.lvl('assets.update'::text) AS lvl))
    WHEN ((source_type)::text = 'ledger_account'::text) THEN GREATEST(( SELECT app.lvl('accounts.delete'::text) AS lvl), ( SELECT app.lvl('accounts.update'::text) AS lvl))
    ELSE ( SELECT app.lvl('transactions.delete'::text) AS lvl)
END = 2) OR ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('debts.delete'::text) AS lvl), ( SELECT app.lvl('debts.update'::text) AS lvl))
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('assets.delete'::text) AS lvl), ( SELECT app.lvl('assets.update'::text) AS lvl))
    WHEN ((source_type)::text = 'ledger_account'::text) THEN GREATEST(( SELECT app.lvl('accounts.delete'::text) AS lvl), ( SELECT app.lvl('accounts.update'::text) AS lvl))
    ELSE ( SELECT app.lvl('transactions.delete'::text) AS lvl)
END = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('debts.delete'::text) AS lvl), ( SELECT app.lvl('debts.update'::text) AS lvl))
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('assets.delete'::text) AS lvl), ( SELECT app.lvl('assets.update'::text) AS lvl))
    WHEN ((source_type)::text = 'ledger_account'::text) THEN GREATEST(( SELECT app.lvl('accounts.delete'::text) AS lvl), ( SELECT app.lvl('accounts.update'::text) AS lvl))
    ELSE ( SELECT app.lvl('transactions.delete'::text) AS lvl)
END >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('debts.delete'::text) AS lvl), ( SELECT app.lvl('debts.update'::text) AS lvl))
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('assets.delete'::text) AS lvl), ( SELECT app.lvl('assets.update'::text) AS lvl))
    WHEN ((source_type)::text = 'ledger_account'::text) THEN GREATEST(( SELECT app.lvl('accounts.delete'::text) AS lvl), ( SELECT app.lvl('accounts.update'::text) AS lvl))
    ELSE ( SELECT app.lvl('transactions.delete'::text) AS lvl)
END = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))) AND (((source_type)::text IS DISTINCT FROM 'private_transfer'::text) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: accounts app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.accounts FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('accounts.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: asset_depreciations app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.asset_depreciations FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (asset_id IN ( SELECT p.id
   FROM public.assets p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: asset_valuations app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.asset_valuations FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (asset_id IN ( SELECT p.id
   FROM public.assets p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: assets app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.assets FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('assets.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: beneficiaries app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.beneficiaries FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.create'::text) AS lvl) = 2) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: budgets app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.budgets FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('budgets.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: categories app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.categories FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.create'::text) AS lvl) = 2) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: credit_payments app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.credit_payments FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('transactions.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('transactions.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('transactions.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: debt_payments app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.debt_payments FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (debt_id IN ( SELECT p.id
   FROM public.debts p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: debts app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.debts FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('debts.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('debts.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('debts.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: family_members app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.family_members FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.manage'::text) AS lvl) = 2)));


--
-- Name: financial_profiles app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.financial_profiles FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('budgets.update'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: goal_entries app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.goal_entries FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (goal_id IN ( SELECT p.id
   FROM public.goals p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: goals app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.goals FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('goals.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('goals.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('goals.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: investment_prices app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.investment_prices FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (investment_id IN ( SELECT p.id
   FROM public.investments p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: investment_trades app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.investment_trades FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (investment_id IN ( SELECT p.id
   FROM public.investments p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me)))));


--
-- Name: investments app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.investments FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('assets.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: invitations app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.invitations FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.invite'::text) AS lvl) = 2) AND (invited_by = ( SELECT app.me() AS me))));


--
-- Name: ledger_accounts app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.ledger_accounts FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('accounts.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: net_worth_snapshots app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.net_worth_snapshots FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('accounts.update'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: plan_checks app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.plan_checks FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('budgets.update'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: profiles app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.profiles FOR INSERT TO kollaruma_app WITH CHECK ((id = ( SELECT app.me() AS me)));


--
-- Name: recurring_transactions app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.recurring_transactions FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (( SELECT app.lvl('transactions.create'::text) AS lvl) = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('transactions.create'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('transactions.create'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: role_permissions app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.role_permissions FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('roles.manage'::text) AS lvl) = 2)));


--
-- Name: roles app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.roles FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('roles.manage'::text) AS lvl) = 2) AND (NOT is_system) AND (key IS NULL)));


--
-- Name: transactions app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.transactions FOR INSERT TO kollaruma_app WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND ((created_by IS NULL) OR (created_by = ( SELECT app.me() AS me))) AND (((private_to IS NULL) AND (
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('debts.create'::text) AS lvl), ( SELECT app.lvl('debts.update'::text) AS lvl))
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('assets.create'::text) AS lvl), ( SELECT app.lvl('assets.update'::text) AS lvl))
    WHEN ((source_type)::text = 'ledger_account'::text) THEN GREATEST(( SELECT app.lvl('accounts.create'::text) AS lvl), ( SELECT app.lvl('accounts.update'::text) AS lvl))
    ELSE ( SELECT app.lvl('transactions.create'::text) AS lvl)
END = 2)) OR ((private_to = ( SELECT app.me() AS me)) AND ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('debts.create'::text) AS lvl), ( SELECT app.lvl('debts.update'::text) AS lvl))
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('assets.create'::text) AS lvl), ( SELECT app.lvl('assets.update'::text) AS lvl))
    WHEN ((source_type)::text = 'ledger_account'::text) THEN GREATEST(( SELECT app.lvl('accounts.create'::text) AS lvl), ( SELECT app.lvl('accounts.update'::text) AS lvl))
    ELSE ( SELECT app.lvl('transactions.create'::text) AS lvl)
END >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('debts.create'::text) AS lvl), ( SELECT app.lvl('debts.update'::text) AS lvl))
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN GREATEST(( SELECT app.lvl('assets.create'::text) AS lvl), ( SELECT app.lvl('assets.update'::text) AS lvl))
    WHEN ((source_type)::text = 'ledger_account'::text) THEN GREATEST(( SELECT app.lvl('accounts.create'::text) AS lvl), ( SELECT app.lvl('accounts.update'::text) AS lvl))
    ELSE ( SELECT app.lvl('transactions.create'::text) AS lvl)
END = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: users app_insert; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_insert ON public.users FOR INSERT TO kollaruma_app WITH CHECK (true);


--
-- Name: accounts app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.accounts FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: asset_depreciations app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.asset_depreciations FOR SELECT TO kollaruma_app USING ((asset_id IN ( SELECT assets.id
   FROM public.assets)));


--
-- Name: asset_valuations app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.asset_valuations FOR SELECT TO kollaruma_app USING ((asset_id IN ( SELECT assets.id
   FROM public.assets)));


--
-- Name: assets app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.assets FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('assets.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: audit_logs app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.audit_logs FOR SELECT TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND ((private_to = ( SELECT app.me() AS me)) OR ((private_to IS NULL) AND ((( SELECT app.lvl('audit.view'::text) AS lvl) = 2) OR (actor_id = ( SELECT app.me() AS me)))))));


--
-- Name: beneficiaries app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.beneficiaries FOR SELECT TO kollaruma_app USING ((household_id = ( SELECT app.hh() AS hh)));


--
-- Name: budgets app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.budgets FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: categories app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.categories FOR SELECT TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) OR (id IN ( SELECT transactions.category_id
   FROM public.transactions
  WHERE (transactions.private_to = ( SELECT app.me() AS me))))));


--
-- Name: credit_payments app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.credit_payments FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: debt_payments app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.debt_payments FOR SELECT TO kollaruma_app USING ((debt_id IN ( SELECT debts.id
   FROM public.debts)));


--
-- Name: debts app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.debts FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('debts.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('debts.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: default_role_permissions app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.default_role_permissions FOR SELECT TO kollaruma_app USING (true);


--
-- Name: family_members app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.family_members FOR SELECT TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.view'::text) AS lvl) = 2)));


--
-- Name: financial_profiles app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.financial_profiles FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('analysis.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('analysis.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: goal_entries app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.goal_entries FOR SELECT TO kollaruma_app USING ((goal_id IN ( SELECT goals.id
   FROM public.goals)));


--
-- Name: goals app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.goals FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('goals.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('goals.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: household_members app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.household_members FOR SELECT TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) OR (user_id = ( SELECT app.me() AS me))));


--
-- Name: households app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.households FOR SELECT TO kollaruma_app USING ((id = ( SELECT app.hh() AS hh)));


--
-- Name: investment_prices app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.investment_prices FOR SELECT TO kollaruma_app USING ((investment_id IN ( SELECT investments.id
   FROM public.investments)));


--
-- Name: investment_trades app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.investment_trades FOR SELECT TO kollaruma_app USING ((investment_id IN ( SELECT investments.id
   FROM public.investments)));


--
-- Name: investments app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.investments FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('assets.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: invitations app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.invitations FOR SELECT TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.invite'::text) AS lvl) = 2)));


--
-- Name: ledger_accounts app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.ledger_accounts FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: net_worth_snapshots app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.net_worth_snapshots FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('analysis.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('analysis.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: permissions app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.permissions FOR SELECT TO kollaruma_app USING (true);


--
-- Name: plan_checks app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.plan_checks FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('analysis.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('analysis.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: profiles app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.profiles FOR SELECT TO kollaruma_app USING (((id = ( SELECT app.me() AS me)) OR (id = ANY (( SELECT app.mates() AS mates)::uuid[]))));


--
-- Name: recurring_transactions app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.recurring_transactions FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: role_permissions app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.role_permissions FOR SELECT TO kollaruma_app USING ((household_id = ( SELECT app.hh() AS hh)));


--
-- Name: roles app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.roles FOR SELECT TO kollaruma_app USING ((household_id = ( SELECT app.hh() AS hh)));


--
-- Name: transactions app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.transactions FOR SELECT TO kollaruma_app USING (((private_to = ( SELECT app.me() AS me)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.view'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.view'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: users app_select; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_select ON public.users FOR SELECT TO kollaruma_app USING ((id = ( SELECT app.me() AS me)));


--
-- Name: accounts app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.accounts FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: asset_depreciations app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.asset_depreciations FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (asset_id IN ( SELECT p.id
   FROM public.assets p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (asset_id IN ( SELECT p.id
   FROM public.assets p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: asset_valuations app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.asset_valuations FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (asset_id IN ( SELECT p.id
   FROM public.assets p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (asset_id IN ( SELECT p.id
   FROM public.assets p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: assets app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.assets FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: beneficiaries app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.beneficiaries FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.update'::text) AS lvl) = 2))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.update'::text) AS lvl) = 2)));


--
-- Name: budgets app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.budgets FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: categories app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.categories FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.update'::text) AS lvl) = 2))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('accounts.update'::text) AS lvl) = 2)));


--
-- Name: credit_payments app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.credit_payments FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('transactions.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('transactions.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: debt_payments app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.debt_payments FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (debt_id IN ( SELECT p.id
   FROM public.debts p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (debt_id IN ( SELECT p.id
   FROM public.debts p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: debts app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.debts FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('debts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('debts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: family_members app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.family_members FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.manage'::text) AS lvl) = 2))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.manage'::text) AS lvl) = 2)));


--
-- Name: financial_profiles app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.financial_profiles FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: goal_entries app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.goal_entries FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (goal_id IN ( SELECT p.id
   FROM public.goals p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (goal_id IN ( SELECT p.id
   FROM public.goals p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: goals app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.goals FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('goals.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('goals.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: household_members app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.household_members FOR UPDATE TO kollaruma_app USING ((((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.manage'::text) AS lvl) = 2)) OR ((household_id = ( SELECT app.hh() AS hh)) AND (user_id = ( SELECT app.me() AS me))))) WITH CHECK ((household_id = ( SELECT app.hh() AS hh)));


--
-- Name: households app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.households FOR UPDATE TO kollaruma_app USING (((id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('household.manage'::text) AS lvl) = 2))) WITH CHECK ((id = ( SELECT app.hh() AS hh)));


--
-- Name: investment_prices app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.investment_prices FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (investment_id IN ( SELECT p.id
   FROM public.investments p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (investment_id IN ( SELECT p.id
   FROM public.investments p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: investment_trades app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.investment_trades FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (investment_id IN ( SELECT p.id
   FROM public.investments p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (investment_id IN ( SELECT p.id
   FROM public.investments p
  WHERE ((p.household_id = ( SELECT app.hh() AS hh)) AND (((p.private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (p.created_by = ( SELECT app.me() AS me))))) OR ((p.private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (p.private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))))));


--
-- Name: investments app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.investments FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('assets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('assets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: invitations app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.invitations FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.invite'::text) AS lvl) = 2))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('members.invite'::text) AS lvl) = 2)));


--
-- Name: ledger_accounts app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.ledger_accounts FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: net_worth_snapshots app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.net_worth_snapshots FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('accounts.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('accounts.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: plan_checks app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.plan_checks FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('budgets.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('budgets.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: profiles app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.profiles FOR UPDATE TO kollaruma_app USING ((id = ( SELECT app.me() AS me))) WITH CHECK ((id = ( SELECT app.me() AS me)));


--
-- Name: recurring_transactions app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.recurring_transactions FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('transactions.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 2) OR ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((( SELECT app.lvl('transactions.update'::text) AS lvl) >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((( SELECT app.lvl('transactions.update'::text) AS lvl) = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: role_permissions app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.role_permissions FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('roles.manage'::text) AS lvl) = 2))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('roles.manage'::text) AS lvl) = 2)));


--
-- Name: roles app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.roles FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('roles.manage'::text) AS lvl) = 2) AND ((key)::text IS DISTINCT FROM 'owner'::text))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (( SELECT app.lvl('roles.manage'::text) AS lvl) = 2)));


--
-- Name: transactions app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.transactions FOR UPDATE TO kollaruma_app USING (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN ( SELECT app.lvl('debts.update'::text) AS lvl)
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN ( SELECT app.lvl('assets.update'::text) AS lvl)
    WHEN ((source_type)::text = 'ledger_account'::text) THEN ( SELECT app.lvl('accounts.update'::text) AS lvl)
    ELSE ( SELECT app.lvl('transactions.update'::text) AS lvl)
END = 2) OR ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN ( SELECT app.lvl('debts.update'::text) AS lvl)
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN ( SELECT app.lvl('assets.update'::text) AS lvl)
    WHEN ((source_type)::text = 'ledger_account'::text) THEN ( SELECT app.lvl('accounts.update'::text) AS lvl)
    ELSE ( SELECT app.lvl('transactions.update'::text) AS lvl)
END = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN ( SELECT app.lvl('debts.update'::text) AS lvl)
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN ( SELECT app.lvl('assets.update'::text) AS lvl)
    WHEN ((source_type)::text = 'ledger_account'::text) THEN ( SELECT app.lvl('accounts.update'::text) AS lvl)
    ELSE ( SELECT app.lvl('transactions.update'::text) AS lvl)
END >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN ( SELECT app.lvl('debts.update'::text) AS lvl)
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN ( SELECT app.lvl('assets.update'::text) AS lvl)
    WHEN ((source_type)::text = 'ledger_account'::text) THEN ( SELECT app.lvl('accounts.update'::text) AS lvl)
    ELSE ( SELECT app.lvl('transactions.update'::text) AS lvl)
END = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[])))) AND (((source_type)::text IS DISTINCT FROM 'private_transfer'::text) OR (created_by = ( SELECT app.me() AS me))))) WITH CHECK (((household_id = ( SELECT app.hh() AS hh)) AND (((private_to IS NULL) AND ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN ( SELECT app.lvl('debts.update'::text) AS lvl)
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN ( SELECT app.lvl('assets.update'::text) AS lvl)
    WHEN ((source_type)::text = 'ledger_account'::text) THEN ( SELECT app.lvl('accounts.update'::text) AS lvl)
    ELSE ( SELECT app.lvl('transactions.update'::text) AS lvl)
END = 2) OR ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN ( SELECT app.lvl('debts.update'::text) AS lvl)
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN ( SELECT app.lvl('assets.update'::text) AS lvl)
    WHEN ((source_type)::text = 'ledger_account'::text) THEN ( SELECT app.lvl('accounts.update'::text) AS lvl)
    ELSE ( SELECT app.lvl('transactions.update'::text) AS lvl)
END = 1) AND (created_by = ( SELECT app.me() AS me))))) OR ((private_to = ( SELECT app.me() AS me)) AND ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN ( SELECT app.lvl('debts.update'::text) AS lvl)
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN ( SELECT app.lvl('assets.update'::text) AS lvl)
    WHEN ((source_type)::text = 'ledger_account'::text) THEN ( SELECT app.lvl('accounts.update'::text) AS lvl)
    ELSE ( SELECT app.lvl('transactions.update'::text) AS lvl)
END >= 1) OR (( SELECT app.lvl('private.manage'::text) AS lvl) = 2))) OR ((
CASE
    WHEN ((source_type)::text = ANY ((ARRAY['debt'::character varying, 'debt_payment'::character varying])::text[])) THEN ( SELECT app.lvl('debts.update'::text) AS lvl)
    WHEN ((source_type)::text = ANY ((ARRAY['asset'::character varying, 'investment_trade'::character varying])::text[])) THEN ( SELECT app.lvl('assets.update'::text) AS lvl)
    WHEN ((source_type)::text = 'ledger_account'::text) THEN ( SELECT app.lvl('accounts.update'::text) AS lvl)
    ELSE ( SELECT app.lvl('transactions.update'::text) AS lvl)
END = 2) AND (private_to = ANY (( SELECT app.kids() AS kids)::uuid[]))))));


--
-- Name: users app_update; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY app_update ON public.users FOR UPDATE TO kollaruma_app USING ((id = ( SELECT app.me() AS me))) WITH CHECK ((id = ( SELECT app.me() AS me)));


--
-- Name: asset_depreciations; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.asset_depreciations ENABLE ROW LEVEL SECURITY;

--
-- Name: asset_valuations; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.asset_valuations ENABLE ROW LEVEL SECURITY;

--
-- Name: assets; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.assets ENABLE ROW LEVEL SECURITY;

--
-- Name: audit_logs; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: beneficiaries; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.beneficiaries ENABLE ROW LEVEL SECURITY;

--
-- Name: budgets; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.budgets ENABLE ROW LEVEL SECURITY;

--
-- Name: categories; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;

--
-- Name: credit_payments; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.credit_payments ENABLE ROW LEVEL SECURITY;

--
-- Name: debt_payments; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.debt_payments ENABLE ROW LEVEL SECURITY;

--
-- Name: debts; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.debts ENABLE ROW LEVEL SECURITY;

--
-- Name: default_role_permissions; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.default_role_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: family_members; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.family_members ENABLE ROW LEVEL SECURITY;

--
-- Name: financial_profiles; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.financial_profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: goal_entries; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.goal_entries ENABLE ROW LEVEL SECURITY;

--
-- Name: goals; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.goals ENABLE ROW LEVEL SECURITY;

--
-- Name: household_members; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.household_members ENABLE ROW LEVEL SECURITY;

--
-- Name: households; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.households ENABLE ROW LEVEL SECURITY;

--
-- Name: investment_prices; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.investment_prices ENABLE ROW LEVEL SECURITY;

--
-- Name: investment_trades; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.investment_trades ENABLE ROW LEVEL SECURITY;

--
-- Name: investments; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.investments ENABLE ROW LEVEL SECURITY;

--
-- Name: invitations; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.invitations ENABLE ROW LEVEL SECURITY;

--
-- Name: ledger_accounts; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.ledger_accounts ENABLE ROW LEVEL SECURITY;

--
-- Name: net_worth_snapshots; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.net_worth_snapshots ENABLE ROW LEVEL SECURITY;

--
-- Name: accounts owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.accounts TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: asset_depreciations owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.asset_depreciations TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: asset_valuations owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.asset_valuations TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: assets owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.assets TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: audit_logs owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.audit_logs TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: beneficiaries owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.beneficiaries TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: budgets owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.budgets TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: categories owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.categories TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: credit_payments owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.credit_payments TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: debt_payments owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.debt_payments TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: debts owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.debts TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: default_role_permissions owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.default_role_permissions TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: family_members owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.family_members TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: financial_profiles owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.financial_profiles TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: goal_entries owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.goal_entries TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: goals owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.goals TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: household_members owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.household_members TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: households owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.households TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: investment_prices owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.investment_prices TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: investment_trades owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.investment_trades TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: investments owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.investments TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: invitations owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.invitations TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: ledger_accounts owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.ledger_accounts TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: net_worth_snapshots owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.net_worth_snapshots TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: permissions owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.permissions TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: plan_checks owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.plan_checks TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: profiles owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.profiles TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: recurring_transactions owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.recurring_transactions TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: role_permissions owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.role_permissions TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: roles owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.roles TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: transactions owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.transactions TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: users owner_all; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY owner_all ON public.users TO kollaruma_owner USING (true) WITH CHECK (true);


--
-- Name: permissions; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: plan_checks; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.plan_checks ENABLE ROW LEVEL SECURITY;

--
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: recurring_transactions; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.recurring_transactions ENABLE ROW LEVEL SECURITY;

--
-- Name: role_permissions; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: roles; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;

--
-- Name: transactions; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;

--
-- Name: users; Type: ROW SECURITY; Schema: public; Owner: kollaruma_owner
--

ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;

--
-- Name: accounts worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.accounts TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: asset_depreciations worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.asset_depreciations TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: asset_valuations worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.asset_valuations TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: assets worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.assets TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: beneficiaries worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.beneficiaries TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: budgets worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.budgets TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: categories worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.categories TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: credit_payments worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.credit_payments TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: debt_payments worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.debt_payments TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: debts worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.debts TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: family_members worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.family_members TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: financial_profiles worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.financial_profiles TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: goal_entries worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.goal_entries TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: goals worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.goals TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: investment_prices worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.investment_prices TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: investment_trades worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.investment_trades TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: investments worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.investments TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: ledger_accounts worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.ledger_accounts TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: net_worth_snapshots worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.net_worth_snapshots TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: plan_checks worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.plan_checks TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: recurring_transactions worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.recurring_transactions TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: transactions worker_household; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_household ON public.transactions TO kollaruma_worker USING ((household_id = ( SELECT app.job_household() AS job_household))) WITH CHECK ((household_id = ( SELECT app.job_household() AS job_household)));


--
-- Name: households worker_list; Type: POLICY; Schema: public; Owner: kollaruma_owner
--

CREATE POLICY worker_list ON public.households FOR SELECT TO kollaruma_worker USING (true);


--
-- Name: SCHEMA app; Type: ACL; Schema: -; Owner: kollaruma_owner
--

GRANT USAGE ON SCHEMA app TO kollaruma_app;
GRANT USAGE ON SCHEMA app TO kollaruma_worker;


--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: kollaruma_owner
--

REVOKE USAGE ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO kollaruma_app;
GRANT USAGE ON SCHEMA public TO kollaruma_worker;


--
-- Name: FUNCTION accept_invitation(hash text); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.accept_invitation(hash text) FROM PUBLIC;
GRANT ALL ON FUNCTION app.accept_invitation(hash text) TO kollaruma_app;


--
-- Name: FUNCTION audit(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.audit() FROM PUBLIC;


--
-- Name: FUNCTION create_household(household_name text, my_relationship text); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.create_household(household_name text, my_relationship text) FROM PUBLIC;
GRANT ALL ON FUNCTION app.create_household(household_name text, my_relationship text) TO kollaruma_app;


--
-- Name: FUNCTION delete_me(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.delete_me() FROM PUBLIC;
GRANT ALL ON FUNCTION app.delete_me() TO kollaruma_app;


--
-- Name: FUNCTION find_invitation(hash text); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.find_invitation(hash text) FROM PUBLIC;
GRANT ALL ON FUNCTION app.find_invitation(hash text) TO kollaruma_app;


--
-- Name: TABLE users; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.users TO kollaruma_app;


--
-- Name: FUNCTION find_user(address text); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.find_user(address text) FROM PUBLIC;
GRANT ALL ON FUNCTION app.find_user(address text) TO kollaruma_app;


--
-- Name: FUNCTION guard_invitation(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.guard_invitation() FROM PUBLIC;


--
-- Name: FUNCTION guard_member(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.guard_member() FROM PUBLIC;


--
-- Name: FUNCTION guard_role_permission(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.guard_role_permission() FROM PUBLIC;


--
-- Name: FUNCTION hh(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.hh() FROM PUBLIC;
GRANT ALL ON FUNCTION app.hh() TO kollaruma_app;


--
-- Name: FUNCTION is_owner(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.is_owner() FROM PUBLIC;
GRANT ALL ON FUNCTION app.is_owner() TO kollaruma_app;


--
-- Name: FUNCTION job_household(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.job_household() FROM PUBLIC;
GRANT ALL ON FUNCTION app.job_household() TO kollaruma_worker;


--
-- Name: FUNCTION keep_an_owner(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.keep_an_owner() FROM PUBLIC;


--
-- Name: FUNCTION kids(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.kids() FROM PUBLIC;
GRANT ALL ON FUNCTION app.kids() TO kollaruma_app;


--
-- Name: FUNCTION leave_household(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.leave_household() FROM PUBLIC;
GRANT ALL ON FUNCTION app.leave_household() TO kollaruma_app;


--
-- Name: FUNCTION lock_identity(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.lock_identity() FROM PUBLIC;


--
-- Name: FUNCTION log(what text, about text); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.log(what text, about text) FROM PUBLIC;
GRANT ALL ON FUNCTION app.log(what text, about text) TO kollaruma_app;


--
-- Name: FUNCTION lvl(perm text); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.lvl(perm text) FROM PUBLIC;
GRANT ALL ON FUNCTION app.lvl(perm text) TO kollaruma_app;


--
-- Name: FUNCTION mates(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.mates() FROM PUBLIC;
GRANT ALL ON FUNCTION app.mates() TO kollaruma_app;


--
-- Name: FUNCTION me(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.me() FROM PUBLIC;
GRANT ALL ON FUNCTION app.me() TO kollaruma_app;
GRANT ALL ON FUNCTION app.me() TO kollaruma_worker;


--
-- Name: FUNCTION member_emails(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.member_emails() FROM PUBLIC;
GRANT ALL ON FUNCTION app.member_emails() TO kollaruma_app;


--
-- Name: FUNCTION purge_households(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.purge_households() FROM PUBLIC;
GRANT ALL ON FUNCTION app.purge_households() TO kollaruma_worker;


--
-- Name: FUNCTION reset_role(role uuid); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.reset_role(role uuid) FROM PUBLIC;


--
-- Name: FUNCTION restore_role(role uuid); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.restore_role(role uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION app.restore_role(role uuid) TO kollaruma_app;


--
-- Name: FUNCTION role_within(role uuid); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.role_within(role uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION app.role_within(role uuid) TO kollaruma_app;


--
-- Name: FUNCTION same_book(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.same_book() FROM PUBLIC;


--
-- Name: FUNCTION shared_private_total(); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.shared_private_total() FROM PUBLIC;
GRANT ALL ON FUNCTION app.shared_private_total() TO kollaruma_app;


--
-- Name: FUNCTION wipe(home uuid, person uuid); Type: ACL; Schema: app; Owner: kollaruma_owner
--

REVOKE ALL ON FUNCTION app.wipe(home uuid, person uuid) FROM PUBLIC;


--
-- Name: TABLE accounts; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.accounts TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.accounts TO kollaruma_worker;


--
-- Name: TABLE asset_depreciations; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.asset_depreciations TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.asset_depreciations TO kollaruma_worker;


--
-- Name: TABLE asset_valuations; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.asset_valuations TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.asset_valuations TO kollaruma_worker;


--
-- Name: TABLE assets; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.assets TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.assets TO kollaruma_worker;


--
-- Name: TABLE audit_logs; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT ON TABLE public.audit_logs TO kollaruma_app;


--
-- Name: TABLE beneficiaries; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.beneficiaries TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.beneficiaries TO kollaruma_worker;


--
-- Name: TABLE budgets; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.budgets TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.budgets TO kollaruma_worker;


--
-- Name: TABLE cache; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.cache TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.cache TO kollaruma_worker;


--
-- Name: TABLE cache_locks; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.cache_locks TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.cache_locks TO kollaruma_worker;


--
-- Name: TABLE categories; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.categories TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.categories TO kollaruma_worker;


--
-- Name: TABLE credit_payments; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.credit_payments TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.credit_payments TO kollaruma_worker;


--
-- Name: TABLE debt_payments; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.debt_payments TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.debt_payments TO kollaruma_worker;


--
-- Name: TABLE debts; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.debts TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.debts TO kollaruma_worker;


--
-- Name: TABLE default_role_permissions; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT ON TABLE public.default_role_permissions TO kollaruma_app;


--
-- Name: TABLE failed_jobs; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.failed_jobs TO kollaruma_app;


--
-- Name: SEQUENCE failed_jobs_id_seq; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT USAGE ON SEQUENCE public.failed_jobs_id_seq TO kollaruma_app;


--
-- Name: TABLE family_members; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.family_members TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.family_members TO kollaruma_worker;


--
-- Name: TABLE financial_profiles; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.financial_profiles TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.financial_profiles TO kollaruma_worker;


--
-- Name: TABLE goal_entries; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.goal_entries TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.goal_entries TO kollaruma_worker;


--
-- Name: TABLE goals; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.goals TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.goals TO kollaruma_worker;


--
-- Name: TABLE household_members; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT ON TABLE public.household_members TO kollaruma_app;


--
-- Name: COLUMN household_members.role_id; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(role_id) ON TABLE public.household_members TO kollaruma_app;


--
-- Name: COLUMN household_members.relationship; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(relationship) ON TABLE public.household_members TO kollaruma_app;


--
-- Name: COLUMN household_members.status; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(status) ON TABLE public.household_members TO kollaruma_app;


--
-- Name: COLUMN household_members.is_child; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(is_child) ON TABLE public.household_members TO kollaruma_app;


--
-- Name: COLUMN household_members.opening_date; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(opening_date) ON TABLE public.household_members TO kollaruma_app;


--
-- Name: COLUMN household_members.updated_at; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(updated_at) ON TABLE public.household_members TO kollaruma_app;


--
-- Name: TABLE households; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT ON TABLE public.households TO kollaruma_app;


--
-- Name: COLUMN households.id; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT(id) ON TABLE public.households TO kollaruma_worker;


--
-- Name: COLUMN households.name; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(name) ON TABLE public.households TO kollaruma_app;
GRANT SELECT(name) ON TABLE public.households TO kollaruma_worker;


--
-- Name: COLUMN households.address; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(address) ON TABLE public.households TO kollaruma_app;


--
-- Name: COLUMN households.city; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(city) ON TABLE public.households TO kollaruma_app;


--
-- Name: COLUMN households.phone; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(phone) ON TABLE public.households TO kollaruma_app;


--
-- Name: COLUMN households.opening_date; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(opening_date) ON TABLE public.households TO kollaruma_app;
GRANT SELECT(opening_date) ON TABLE public.households TO kollaruma_worker;


--
-- Name: COLUMN households.delete_at; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(delete_at) ON TABLE public.households TO kollaruma_app;
GRANT SELECT(delete_at) ON TABLE public.households TO kollaruma_worker;


--
-- Name: COLUMN households.updated_at; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(updated_at) ON TABLE public.households TO kollaruma_app;


--
-- Name: TABLE investment_prices; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.investment_prices TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.investment_prices TO kollaruma_worker;


--
-- Name: TABLE investment_trades; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.investment_trades TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.investment_trades TO kollaruma_worker;


--
-- Name: TABLE investments; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.investments TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.investments TO kollaruma_worker;


--
-- Name: TABLE invitations; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.invitations TO kollaruma_app;


--
-- Name: TABLE job_batches; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.job_batches TO kollaruma_app;


--
-- Name: TABLE jobs; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.jobs TO kollaruma_app;


--
-- Name: SEQUENCE jobs_id_seq; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT USAGE ON SEQUENCE public.jobs_id_seq TO kollaruma_app;


--
-- Name: TABLE ledger_accounts; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.ledger_accounts TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.ledger_accounts TO kollaruma_worker;


--
-- Name: TABLE market_prices; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.market_prices TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.market_prices TO kollaruma_worker;


--
-- Name: SEQUENCE migrations_id_seq; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT USAGE ON SEQUENCE public.migrations_id_seq TO kollaruma_app;


--
-- Name: TABLE net_worth_snapshots; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.net_worth_snapshots TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.net_worth_snapshots TO kollaruma_worker;


--
-- Name: TABLE password_reset_tokens; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.password_reset_tokens TO kollaruma_app;


--
-- Name: TABLE permissions; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT ON TABLE public.permissions TO kollaruma_app;


--
-- Name: TABLE plan_checks; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.plan_checks TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.plan_checks TO kollaruma_worker;


--
-- Name: TABLE profiles; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.profiles TO kollaruma_app;


--
-- Name: TABLE recurring_transactions; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.recurring_transactions TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.recurring_transactions TO kollaruma_worker;


--
-- Name: TABLE role_permissions; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE ON TABLE public.role_permissions TO kollaruma_app;


--
-- Name: COLUMN role_permissions.scope; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(scope) ON TABLE public.role_permissions TO kollaruma_app;


--
-- Name: TABLE roles; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE ON TABLE public.roles TO kollaruma_app;


--
-- Name: COLUMN roles.name; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(name) ON TABLE public.roles TO kollaruma_app;


--
-- Name: COLUMN roles.updated_at; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT UPDATE(updated_at) ON TABLE public.roles TO kollaruma_app;


--
-- Name: TABLE sessions; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.sessions TO kollaruma_app;


--
-- Name: TABLE transactions; Type: ACL; Schema: public; Owner: kollaruma_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.transactions TO kollaruma_app;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.transactions TO kollaruma_worker;


--
-- PostgreSQL database dump complete
--


