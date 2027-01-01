<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;

/**
 * Pemisahan data di database (Row Level Security). Aplikasi masuk sebagai kollaruma_app yang tidak memiliki tabel,
 * sehingga aturan ini tetap berlaku walaupun ada kueri aplikasi yang lupa menyaring.
 */
return new class extends Migration
{
    /** Tabel induk => kelompok izinnya. Semua punya private_to. */
    private const BOOKS = [
        'accounts' => 'accounts', 'ledger_accounts' => 'accounts', 'recurring_transactions' => 'transactions', 'credit_payments' => 'transactions', 'budgets' => 'budgets',
        'assets' => 'assets', 'investments' => 'assets', 'debts' => 'debts', 'goals' => 'goals',
    ];

    /** Tabel rincian => [induk, kolom induk]. Haknya mengikuti induknya. */
    private const DETAILS = [
        'asset_depreciations' => ['assets', 'asset_id'], 'asset_valuations' => ['assets', 'asset_id'], 'debt_payments' => ['debts', 'debt_id'],
        'investment_trades' => ['investments', 'investment_id'], 'investment_prices' => ['investments', 'investment_id'], 'goal_entries' => ['goals', 'goal_id'],
    ];

    /** Kolom rekening yang harus sepembukuan dengan barisnya. */
    private const SAME_BOOK = [
        'transactions' => ['-', '-', 'account_id', 'to_account_id'], 'recurring_transactions' => ['-', '-', 'account_id', 'to_account_id'], 'credit_payments' => ['-', '-', 'account_id', 'from_account_id'],
        'assets' => ['-', '-', 'account_id'], 'debts' => ['-', '-', 'account_id'], 'debt_payments' => ['debts', 'debt_id', 'account_id'], 'investment_trades' => ['investments', 'investment_id', 'account_id'],
    ];

    private const AUDITED = ['accounts', 'ledger_accounts', 'recurring_transactions', 'credit_payments', 'budgets', 'assets', 'investments', 'debts', 'goals', 'transactions', 'categories', 'beneficiaries', 'family_members', 'household_members', 'roles', 'role_permissions', 'invitations'];

    private const ME = '(SELECT app.me())';

    private const HH = '(SELECT app.hh())';

    private const KIDS = 'private_to = ANY ((SELECT app.kids())::uuid[])';

    private function level(string $permission): string
    {
        return "(SELECT app.lvl('$permission'))";
    }

    private function policy(string $table, string $for, ?string $using, ?string $check = null): void
    {
        $name = strtolower($for);
        DB::statement("CREATE POLICY app_$name ON $table FOR $for TO kollaruma_app".($using ? " USING ($using)" : '').($check ? " WITH CHECK ($check)" : ''));
    }

    /** Boleh dilihat: data bersama sesuai izin, data anak bagi yang berizin, dan data pribadi sendiri. */
    private function readable(string $level): string
    {
        return 'private_to = '.self::ME.' OR (household_id = '.self::HH." AND ((private_to IS NULL AND ($level = 2 OR ($level = 1 AND created_by = ".self::ME.'))) OR '.self::KIDS.'))';
    }

    /** Boleh diubah atau dihapus. */
    private function writable(string $level, string $prefix = ''): string
    {
        $p = $prefix ? "$prefix." : '';

        return "{$p}household_id = ".self::HH." AND (({$p}private_to IS NULL AND ($level = 2 OR ($level = 1 AND {$p}created_by = ".self::ME.")))
            OR ({$p}private_to = ".self::ME." AND ($level >= 1 OR ".$this->level('private.manage')." = 2))
            OR ($level = 2 AND $p".self::KIDS.'))';
    }

    /** Boleh ditambah. Pembuat selalu diri sendiri, atau kosong untuk catatan otomatis. */
    private function insertable(string $level): string
    {
        return 'household_id = '.self::HH.' AND (created_by IS NULL OR created_by = '.self::ME.") AND ((private_to IS NULL AND $level = 2)
            OR (private_to = ".self::ME." AND ($level >= 1 OR ".$this->level('private.manage')." = 2))
            OR ($level = 2 AND ".self::KIDS.'))';
    }

    public function up(): void
    {
        DB::unprepared(file_get_contents(database_path('access/functions.sql')));
        $owner = DB::selectOne('SELECT current_user AS u')->u;

        // Data keuangan
        foreach (self::BOOKS as $table => $r) {
            $this->policy($table, 'SELECT', $this->readable($this->level("$r.view")));
            $this->policy($table, 'INSERT', null, $this->insertable($this->level("$r.create")));
            $this->policy($table, 'UPDATE', $this->writable($this->level("$r.update")), $this->writable($this->level("$r.update")));
            $this->policy($table, 'DELETE', $this->writable($this->level("$r.delete")));
        }
        foreach (self::DETAILS as $table => [$parent, $key]) {
            $edit = 'household_id = '.self::HH." AND $key IN (SELECT p.id FROM $parent p WHERE ".$this->writable($this->level(self::BOOKS[$parent].'.update'), 'p').')';
            $this->policy($table, 'SELECT', "$key IN (SELECT id FROM $parent)");
            $this->policy($table, 'INSERT', null, "$edit AND (created_by IS NULL OR created_by = ".self::ME.')');
            $this->policy($table, 'UPDATE', $edit, $edit);
            $this->policy($table, 'DELETE', $edit);
        }
        // Transaksi turunan mengikuti izin sumbernya: cicilan = utang, beli aset atau investasi = aset, mutasi akun = rekening.
        $tx = fn (string ...$actions) => "(CASE WHEN source_type IN ('debt', 'debt_payment') THEN ".$this->most('debts', $actions)." WHEN source_type IN ('asset', 'investment_trade') THEN ".$this->most('assets', $actions)
            ." WHEN source_type = 'ledger_account' THEN ".$this->most('accounts', $actions).' ELSE '.$this->level("transactions.$actions[0]").' END)';
        // Dua sisi pemindahan ke rekening pribadi hanya diubah oleh yang mencatatnya, supaya keduanya selalu cocok.
        $pair = " AND (source_type IS DISTINCT FROM 'private_transfer' OR created_by = ".self::ME.')';
        $this->policy('transactions', 'SELECT', $this->readable($this->level('transactions.view')));
        $this->policy('transactions', 'INSERT', null, $this->insertable($tx('create', 'update')));
        $this->policy('transactions', 'UPDATE', $this->writable($tx('update')).$pair, $this->writable($tx('update')));
        $this->policy('transactions', 'DELETE', $this->writable($tx('delete', 'update')).$pair);

        // Daftar kategori dan peruntukan dipakai semua anggota untuk mencatat, jadi terbaca di dalam keluarga.
        // Mantan anggota tetap membaca nama kategori pada data pribadinya sendiri.
        $this->policy('categories', 'SELECT', 'household_id = '.self::HH.' OR id IN (SELECT category_id FROM transactions WHERE private_to = '.self::ME.')');
        $this->policy('beneficiaries', 'SELECT', 'household_id = '.self::HH);
        foreach (['categories', 'beneficiaries'] as $table) {
            $edit = fn (string $a) => 'household_id = '.self::HH.' AND '.$this->level("accounts.$a").' = 2';
            $this->policy($table, 'INSERT', null, $edit('create').' AND (created_by IS NULL OR created_by = '.self::ME.')');
            $this->policy($table, 'UPDATE', $edit('update'), $edit('update'));
            $this->policy($table, 'DELETE', $edit('delete'));
        }
        // Data diri keluarga: terbaca oleh yang boleh melihat data bersama, dikelola oleh yang mengelola anggota.
        $manage = 'household_id = '.self::HH.' AND '.$this->level('members.manage').' = 2';
        $this->policy('family_members', 'SELECT', 'household_id = '.self::HH.' AND '.$this->level('accounts.view').' = 2');
        $this->policy('family_members', 'INSERT', null, $manage);
        $this->policy('family_members', 'UPDATE', $manage, $manage);
        $this->policy('family_members', 'DELETE', $manage);
        // Analisa: dibaca dengan izin analisa, diisi oleh yang mengelola anggaran atau pemilik pembukuan pribadinya.
        foreach (['financial_profiles' => 'budgets.update', 'plan_checks' => 'budgets.update', 'net_worth_snapshots' => 'accounts.update'] as $table => $write) {
            $this->policy($table, 'SELECT', $this->readable($this->level('analysis.view')));
            $this->policy($table, 'INSERT', null, $this->insertable($this->level($write)));
            $this->policy($table, 'UPDATE', $this->writable($this->level($write)), $this->writable($this->level($write)));
            $this->policy($table, 'DELETE', $this->writable($this->level($write)));
        }

        // Keluarga, anggota, dan peran
        $this->policy('households', 'SELECT', 'id = '.self::HH);
        $this->policy('households', 'UPDATE', 'id = '.self::HH.' AND '.$this->level('household.manage').' = 2', 'id = '.self::HH);
        $this->policy('household_members', 'SELECT', 'household_id = '.self::HH.' OR user_id = '.self::ME);
        $this->policy('household_members', 'UPDATE', "$manage OR (household_id = ".self::HH.' AND user_id = '.self::ME.')', 'household_id = '.self::HH);
        $this->policy('roles', 'SELECT', 'household_id = '.self::HH);
        $roles = 'household_id = '.self::HH.' AND '.$this->level('roles.manage').' = 2';
        $this->policy('roles', 'INSERT', null, "$roles AND NOT is_system AND key IS NULL");
        $this->policy('roles', 'UPDATE', "$roles AND key IS DISTINCT FROM 'owner'", $roles);
        $this->policy('roles', 'DELETE', "$roles AND NOT is_system");
        $this->policy('role_permissions', 'SELECT', 'household_id = '.self::HH);
        $this->policy('role_permissions', 'INSERT', null, $roles);
        $this->policy('role_permissions', 'UPDATE', $roles, $roles);
        $this->policy('role_permissions', 'DELETE', $roles);
        $invite = 'household_id = '.self::HH.' AND '.$this->level('members.invite').' = 2';
        $this->policy('invitations', 'SELECT', $invite);
        $this->policy('invitations', 'INSERT', null, "$invite AND invited_by = ".self::ME);
        $this->policy('invitations', 'UPDATE', $invite, $invite);
        foreach (['permissions', 'default_role_permissions'] as $table) {
            $this->policy($table, 'SELECT', 'true');
        }
        $this->policy('audit_logs', 'SELECT', 'household_id = '.self::HH.' AND (private_to = '.self::ME.' OR (private_to IS NULL AND ('.$this->level('audit.view').' = 2 OR actor_id = '.self::ME.')))');

        // Akun login dan profil
        $this->policy('users', 'SELECT', 'id = '.self::ME);
        $this->policy('users', 'INSERT', null, 'true');
        $this->policy('users', 'UPDATE', 'id = '.self::ME, 'id = '.self::ME);
        $this->policy('profiles', 'SELECT', 'id = '.self::ME.' OR id = ANY ((SELECT app.mates())::uuid[])');
        $this->policy('profiles', 'INSERT', null, 'id = '.self::ME);
        $this->policy('profiles', 'UPDATE', 'id = '.self::ME, 'id = '.self::ME);

        foreach ($this->protectedTables() as $table) {
            DB::statement("ALTER TABLE $table ENABLE ROW LEVEL SECURITY");
            DB::statement("ALTER TABLE $table FORCE ROW LEVEL SECURITY");
            // Pemilik tabel hanya dipakai migrasi, backup, dan fungsi resmi di skema app.
            DB::statement("CREATE POLICY owner_all ON $table TO \"$owner\" USING (true) WITH CHECK (true)");
        }

        // Proses harian hanya melihat keluarga yang sedang dikerjakan.
        $finance = $this->financeTables();
        foreach ($finance as $table) {
            DB::statement("CREATE POLICY worker_household ON $table TO kollaruma_worker USING (household_id = (SELECT app.job_household())) WITH CHECK (household_id = (SELECT app.job_household()))");
        }
        DB::statement('CREATE POLICY worker_list ON households FOR SELECT TO kollaruma_worker USING (true)');

        // Pemicu
        foreach ($finance as $table) {
            DB::statement("CREATE TRIGGER lock_identity BEFORE UPDATE ON $table FOR EACH ROW EXECUTE FUNCTION app.lock_identity()");
        }
        foreach (self::SAME_BOOK as $table => $args) {
            // Hanya bila rekeningnya ikut diubah: penghapusan akun login mengosongkan created_by tanpa menyentuh rekening.
            $columns = implode(', ', array_filter(array_slice($args, 1), fn ($c) => $c !== '-'));
            DB::statement("CREATE TRIGGER same_book BEFORE INSERT OR UPDATE OF $columns ON $table FOR EACH ROW EXECUTE FUNCTION app.same_book('".implode("', '", $args)."')");
        }
        DB::statement('CREATE TRIGGER guard_member BEFORE UPDATE ON household_members FOR EACH ROW EXECUTE FUNCTION app.guard_member()');
        DB::statement('CREATE TRIGGER keep_an_owner AFTER UPDATE OR DELETE ON household_members FOR EACH ROW EXECUTE FUNCTION app.keep_an_owner()');
        DB::statement('CREATE TRIGGER guard_role_permission BEFORE INSERT OR UPDATE OR DELETE ON role_permissions FOR EACH ROW EXECUTE FUNCTION app.guard_role_permission()');
        DB::statement('CREATE TRIGGER guard_invitation BEFORE INSERT OR UPDATE ON invitations FOR EACH ROW EXECUTE FUNCTION app.guard_invitation()');
        foreach (self::AUDITED as $table) {
            DB::statement("CREATE TRIGGER audit AFTER INSERT OR UPDATE OR DELETE ON $table FOR EACH ROW EXECUTE FUNCTION app.audit()");
        }

        $this->grants($finance);
    }

    private function most(string $resource, array $actions): string
    {
        $levels = array_map(fn ($a) => $this->level("$resource.$a"), $actions);

        return count($levels) > 1 ? 'greatest('.implode(', ', $levels).')' : $levels[0];
    }

    private function financeTables(): array
    {
        return [...array_keys(self::BOOKS), ...array_keys(self::DETAILS), 'transactions', 'categories', 'beneficiaries', 'family_members', 'financial_profiles', 'plan_checks', 'net_worth_snapshots'];
    }

    private function protectedTables(): array
    {
        return [...$this->financeTables(), 'households', 'household_members', 'roles', 'role_permissions', 'permissions', 'default_role_permissions', 'invitations', 'audit_logs', 'users', 'profiles'];
    }

    /** Hak akses tabel. Yang tidak disebut di sini ditolak. */
    private function grants(array $finance): void
    {
        $run = fn (string $sql) => DB::statement($sql);
        $run('REVOKE ALL ON SCHEMA public FROM PUBLIC');
        $run('REVOKE ALL ON ALL FUNCTIONS IN SCHEMA app FROM PUBLIC');
        $run('GRANT USAGE ON SCHEMA public, app TO kollaruma_app, kollaruma_worker');
        $run('GRANT SELECT, INSERT, UPDATE, DELETE ON '.implode(', ', $finance).' TO kollaruma_app, kollaruma_worker');
        $run('GRANT SELECT ON permissions, default_role_permissions, households, household_members, invitations, audit_logs TO kollaruma_app');
        $run('GRANT UPDATE (name, address, city, phone, opening_date, delete_at, updated_at) ON households TO kollaruma_app');
        $run('GRANT UPDATE (role_id, relationship, status, is_child, opening_date, updated_at) ON household_members TO kollaruma_app');
        $run('GRANT SELECT, INSERT, DELETE ON roles, role_permissions TO kollaruma_app');
        $run('GRANT UPDATE (name, updated_at) ON roles TO kollaruma_app');
        $run('GRANT UPDATE (scope) ON role_permissions TO kollaruma_app');
        $run('GRANT INSERT, UPDATE ON invitations TO kollaruma_app');
        $run('GRANT SELECT, INSERT, UPDATE ON users, profiles TO kollaruma_app');
        $run('GRANT SELECT (id, name, opening_date, delete_at) ON households TO kollaruma_worker');
        // Tabel kerangka Laravel dan harga pasar umum, tanpa data keuangan pelanggan yang terbaca.
        $run('GRANT SELECT, INSERT, UPDATE, DELETE ON market_prices, cache, cache_locks TO kollaruma_app, kollaruma_worker');
        $run('GRANT SELECT, INSERT, UPDATE, DELETE ON sessions, password_reset_tokens, jobs, job_batches, failed_jobs TO kollaruma_app');
        $run('GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO kollaruma_app');
        $run('GRANT EXECUTE ON FUNCTION app.me(), app.hh(), app.is_owner(), app.lvl(text), app.kids(), app.mates(), app.role_within(uuid), app.create_household(text, text), app.restore_role(uuid), app.find_invitation(text), app.accept_invitation(text), app.find_user(text), app.member_emails(), app.leave_household(), app.delete_me(), app.shared_private_total(), app.log(text, text) TO kollaruma_app');
        $run('GRANT EXECUTE ON FUNCTION app.job_household(), app.purge_households(), app.me() TO kollaruma_worker');
    }

    public function down(): void
    {
        foreach ($this->protectedTables() as $table) {
            foreach (DB::select('SELECT policyname FROM pg_policies WHERE schemaname = current_schema() AND tablename = ?', [$table]) as $p) {
                DB::statement("DROP POLICY $p->policyname ON $table");
            }
            DB::statement("ALTER TABLE $table NO FORCE ROW LEVEL SECURITY");
            DB::statement("ALTER TABLE $table DISABLE ROW LEVEL SECURITY");
        }
        // Pemicu ikut terhapus bersama fungsinya.
        DB::statement('DROP SCHEMA app CASCADE');
    }
};
