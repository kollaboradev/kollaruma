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
\.


--
-- Data for Name: asset_depreciations; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.asset_depreciations (id, household_id, created_by, asset_id, sequence, date, amount, book_value) FROM stdin;
\.


--
-- Data for Name: asset_valuations; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.asset_valuations (id, household_id, created_by, asset_id, date, value, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: assets; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.assets (id, household_id, created_by, private_to, name, type, acquired_at, cost, salvage_value, method, useful_life_months, current_value, account_id, sold_at, sold_price, note, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: audit_logs; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.audit_logs (id, household_id, actor_id, private_to, action, target, created_at) FROM stdin;
\.


--
-- Data for Name: beneficiaries; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.beneficiaries (id, household_id, created_by, name, icon, is_archived, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: budgets; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.budgets (id, household_id, created_by, private_to, category_id, period, amount, created_at, updated_at) FROM stdin;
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
\.


--
-- Data for Name: credit_payments; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.credit_payments (id, household_id, created_by, private_to, account_id, from_account_id, transaction_id, date, principal, interest, note, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: debt_payments; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.debt_payments (id, household_id, created_by, debt_id, account_id, date, principal, interest, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: debts; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.debts (id, household_id, created_by, private_to, direction, name, counterparty, type, purpose, start_date, initial_balance, balance, apr, minimum_payment, due_day, tenor_months, account_id, note, created_at, updated_at) FROM stdin;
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
\.


--
-- Data for Name: financial_profiles; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.financial_profiles (id, household_id, created_by, private_to, birth_date, marital, dependants, income_type, retire_age, health, life_cover, no_debt, no_invest, inflation, return_before, return_after, years, spending_share, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: goal_entries; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.goal_entries (id, household_id, created_by, goal_id, date, amount, note, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: goals; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.goals (id, household_id, created_by, private_to, type, name, target_amount, target_date, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: household_members; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.household_members (id, household_id, user_id, role_id, relationship, status, is_child, opening_date, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: households; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.households (id, name, address, city, phone, opening_date, delete_at, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: investment_prices; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.investment_prices (id, household_id, created_by, investment_id, date, price) FROM stdin;
\.


--
-- Data for Name: investment_trades; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.investment_trades (id, household_id, created_by, investment_id, account_id, side, date, quantity, price, fee, realized_gain, reference, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: investments; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.investments (id, household_id, created_by, private_to, type, brand, code, unit_weight, kind, name, platform, manager, quantity, avg_cost, current_price, priced_at, auto_price, store_price, price_source, annual_rate, tax_rate, maturity_date, rollover, note, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: invitations; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.invitations (id, household_id, email, role_id, relationship, token_hash, expires_at, accepted_at, revoked_at, consent_at, invited_by, created_at, updated_at) FROM stdin;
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
\.


--
-- Data for Name: market_prices; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.market_prices (id, kind, symbol, weight, price, store_price, source, date, created_at, updated_at) FROM stdin;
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
\.


--
-- Data for Name: recurring_transactions; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.recurring_transactions (id, household_id, created_by, private_to, type, account_id, to_account_id, category_id, beneficiary_id, amount, description, frequency, start_date, next_date, end_date, runs, is_active, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: role_permissions; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.role_permissions (id, household_id, role_id, permission_id, scope) FROM stdin;
\.


--
-- Data for Name: roles; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.roles (id, household_id, key, name, is_system, created_at, updated_at) FROM stdin;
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
\.


--
-- Data for Name: users; Type: TABLE DATA; Schema: public; Owner: kollaruma_owner
--

COPY public.users (id, email, email_verified_at, password, two_factor_secret, two_factor_recovery_codes, two_factor_confirmed_at, remember_token, created_at, updated_at) FROM stdin;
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


