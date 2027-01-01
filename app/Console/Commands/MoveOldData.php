<?php

namespace App\Console\Commands;

use Illuminate\Console\Command;
use Illuminate\Database\Connection;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;
use RuntimeException;

/**
 * Pindahkan data dari versi lama (MariaDB, satu keluarga per akun) ke PostgreSQL multiuser.
 * Database lama hanya dibaca. Semua penulisan dalam satu transaksi: bila satu angka saja tidak cocok, tidak ada yang tersimpan.
 */
class MoveOldData extends Command
{
    protected $signature = 'finance:pindah {--coba : Periksa saja, tidak menyimpan apa pun} {--email-terverifikasi : Anggap email akun lama sudah diverifikasi}';

    protected $description = 'Pindahkan data versi lama (MariaDB) ke database multiuser';

    /** Tabel milik satu akun, induk lebih dahulu. */
    private const TABLES = [
        'beneficiaries', 'categories', 'accounts', 'ledger_accounts', 'budgets', 'assets', 'debts', 'investments', 'goals', 'recurring_transactions', 'transactions', 'credit_payments', 'net_worth_snapshots', 'family_members', 'financial_profiles', 'plan_checks',
    ];

    /** Rincian => [tabel induk, kolom]. */
    private const DETAILS = [
        'asset_depreciations' => ['assets', 'asset_id'], 'asset_valuations' => ['assets', 'asset_id'], 'debt_payments' => ['debts', 'debt_id'],
        'investment_trades' => ['investments', 'investment_id'], 'investment_prices' => ['investments', 'investment_id'], 'goal_entries' => ['goals', 'goal_id'],
    ];

    private const REFERENCES = [
        'account_id' => 'accounts', 'to_account_id' => 'accounts', 'from_account_id' => 'accounts', 'category_id' => 'categories', 'beneficiary_id' => 'beneficiaries', 'parent_id' => 'categories', 'transaction_id' => 'transactions',
        'asset_id' => 'assets', 'debt_id' => 'debts', 'investment_id' => 'investments', 'goal_id' => 'goals',
    ];

    private const SOURCES = [
        'recurring' => 'recurring_transactions', 'asset' => 'assets', 'debt' => 'debts', 'investment' => 'investments', 'transaction' => 'transactions', 'credit_payment' => 'credit_payments', 'ledger_account' => 'ledger_accounts',
        'debt_payment' => 'debt_payments', 'investment_trade' => 'investment_trades',
    ];

    private Connection $old;

    private Connection $new;

    /** @var array<string, array<int, string>> tabel => ID lama => UUID baru */
    private array $ids = [];

    /** @var array<int, object> ID akun lama pemilik data => {household, users} */
    private array $homes = [];

    public function handle(): int
    {
        [$this->old, $this->new] = [DB::connection('legacy'), DB::connection('owner')];
        try {
            $this->old->statement('SET SESSION TRANSACTION READ ONLY');
            $this->old->beginTransaction();
            $this->new->transaction(function () {
                $this->check();
                $this->people();
                foreach ([...self::TABLES, ...array_keys(self::DETAILS)] as $table) {
                    // Riwayat aktivitas dimulai dari pemakaian versi baru, bukan dari pemindahan ini.
                    $audited = $this->new->selectOne("SELECT 1 FROM pg_trigger WHERE tgrelid = ?::regclass AND tgname = 'audit'", [$table]);
                    $audited && $this->new->statement("ALTER TABLE $table DISABLE TRIGGER audit");
                    $this->copy($table);
                    $audited && $this->new->statement("ALTER TABLE $table ENABLE TRIGGER audit");
                }
                $this->sources();
                $this->prices();
                $this->compare();
                if ($this->option('coba')) {
                    throw new RuntimeException('coba');
                }
            });
        } catch (RuntimeException $e) {
            if ($e->getMessage() === 'coba') {
                $this->info('Pemeriksaan selesai dan semuanya cocok. Tidak ada yang disimpan.');

                return 0;
            }
            $this->error('Dihentikan, tidak ada yang disimpan. '.($e instanceof \PDOException ? 'Kesalahan database '.$e->getCode().'.' : $e->getMessage()));
            $e instanceof \PDOException && $this->getOutput()->isVerbose() && $this->line($e->getMessage());

            return 1;
        } finally {
            $this->old->rollBack();
        }
        $this->info('Selesai. '.count($this->homes).' keluarga dipindahkan. Database lama tidak diubah, simpan sampai Anda yakin.');

        return 0;
    }

    /** Setiap baris harus punya satu pemilik yang jelas. Bila tidak, berhenti dan laporkan; jangan menebak. */
    private function check(): void
    {
        if ($this->new->table('households')->exists() || $this->new->table('users')->exists()) {
            throw new RuntimeException('Database baru sudah berisi akun. Pemindahan hanya untuk database kosong.');
        }
        $problems = [];
        $users = $this->old->table('users')->orderBy('id')->get()->keyBy('id');
        foreach ($users->groupBy(fn ($u) => mb_strtolower(trim($u->email)))->filter(fn ($g) => $g->count() > 1) as $email => $g) {
            $problems[] = 'Email yang sama dipakai akun '.$g->pluck('id')->implode(', ');
        }
        foreach ($users as $u) {
            if ($u->is_owner) {
                continue;
            }
            $owners = $u->family_id ? $users->where('family_id', $u->family_id)->where('is_owner', 1)->count() : 0;
            if ($owners !== 1) {
                $problems[] = "Akun {$u->id} bukan pengelola dan keluarganya punya $owners pengelola";
            }
        }
        foreach (self::TABLES as $t) {
            foreach ($this->old->table($t)->selectRaw('user_id, COUNT(*) AS n')->groupBy('user_id')->get() as $r) {
                $owner = $users->get($r->user_id);
                if (! $owner || ! $owner->is_owner) {
                    $problems[] = "$t: {$r->n} baris milik akun {$r->user_id} yang bukan pengelola, pemiliknya tidak jelas";
                }
            }
            // Relasi lama hanya menunjuk ID, jadi pastikan keduanya milik orang yang sama.
            foreach (array_intersect_key(self::REFERENCES, array_flip($this->columns($this->old, $t))) as $column => $parent) {
                if ($n = $this->old->table("$t AS a")->join("$parent AS b", 'b.id', '=', "a.$column")->whereColumn('a.user_id', '!=', 'b.user_id')->count()) {
                    $problems[] = "$t: $n baris memakai $column milik akun lain";
                }
            }
        }
        foreach (self::DETAILS as $t => [$parent, $column]) {
            if (in_array('account_id', $this->columns($this->old, $t)) && $n = $this->old->table("$t AS a")->join("$parent AS b", 'b.id', '=', "a.$column")->join('accounts AS c', 'c.id', '=', 'a.account_id')->whereColumn('b.user_id', '!=', 'c.user_id')->count()) {
                $problems[] = "$t: $n baris memakai rekening milik akun lain";
            }
        }
        $unknown = $this->old->table('transactions')->whereNotNull('source_type')->whereNotIn('source_type', array_keys(self::SOURCES))->distinct()->pluck('source_type');
        if ($unknown->isNotEmpty()) {
            $problems[] = 'transactions: sumber tidak dikenal '.$unknown->implode(', ');
        }
        if ($problems) {
            throw new RuntimeException("Pemilik data tidak jelas:\n- ".implode("\n- ", $problems));
        }
    }

    /** @return string[] */
    private function columns(Connection $c, string $table): array
    {
        return $c->getSchemaBuilder()->getColumnListing($table);
    }

    /** Akun, profil, keluarga, peran, dan keanggotaan. */
    private function people(): void
    {
        $families = $this->old->table('families')->get()->keyBy('id');
        $users = $this->old->table('users')->orderBy('id')->get();
        foreach ($users as $u) {
            $this->ids['users'][$u->id] = (string) Str::uuid7();
            $verified = $u->email_verified_at ?? ($this->option('email-terverifikasi') ? now() : null);
            $this->new->table('users')->insert(['id' => $this->ids['users'][$u->id], 'email' => mb_strtolower(trim($u->email)), 'email_verified_at' => $verified, 'password' => $u->password, 'created_at' => $u->created_at, 'updated_at' => $u->updated_at]);
            $this->new->table('profiles')->insert(['id' => $this->ids['users'][$u->id], 'full_name' => $u->name, 'created_at' => $u->created_at, 'updated_at' => $u->updated_at]);
        }
        foreach ($users->where('is_owner', 1) as $owner) {
            $family = $families->get($owner->family_id);
            $me = $this->ids['users'][$owner->id];
            // Fungsi yang sama dengan pendaftaran biasa, sehingga peran dan izinnya sama.
            $this->new->select("SELECT set_config('app.user_id', ?, true)", [$me]);
            // Pendaftaran mewajibkan email terverifikasi; di sini tandanya dikembalikan sesudahnya.
            $verified = $this->new->table('users')->where('id', $me)->value('email_verified_at');
            $this->new->table('users')->where('id', $me)->update(['email_verified_at' => now()]);
            $this->new->select('SELECT app.create_household(?, ?)', [$family->name ?? 'Keluarga', $owner->role]);
            $this->new->table('users')->where('id', $me)->update(['email_verified_at' => $verified]);
            $home = $this->new->table('household_members')->where('user_id', $me)->value('household_id');
            $this->new->table('households')->where('id', $home)->update(['address' => $family->address ?? null, 'city' => $family->city ?? null, 'phone' => $family->phone ?? null, 'opening_date' => $owner->opening_date, 'created_at' => $owner->created_at]);
            $manager = $this->new->table('roles')->where('household_id', $home)->where('key', 'manager')->value('id');
            // Akun lain di keluarga yang sama dulu boleh mengubah semua catatan, jadi menjadi Pengelola.
            foreach ($owner->family_id ? $users->where('family_id', $owner->family_id)->where('is_owner', 0) : [] as $u) {
                $this->new->table('household_members')->insert(['household_id' => $home, 'user_id' => $this->ids['users'][$u->id], 'role_id' => $manager, 'relationship' => $u->role, 'created_at' => $u->created_at, 'updated_at' => $u->updated_at]);
            }
            $this->homes[$owner->id] = $home;
        }
        $this->new->select("SELECT set_config('app.user_id', '', true)");
    }

    private function copy(string $table): void
    {
        $columns = array_flip($this->columns($this->new, $table));
        $flags = $this->new->table('information_schema.columns')->where('table_schema', 'public')->where('table_name', $table)->where('data_type', 'boolean')->pluck('column_name')->all();
        [$parent, $key] = self::DETAILS[$table] ?? [null, null];
        $query = $parent
            ? $this->old->table("$table AS a")->join("$parent AS b", 'b.id', '=', "a.$key")->select('a.*', 'b.user_id AS _owner')->orderBy('a.id')
            : $this->old->table("$table AS a")->select('a.*', 'a.user_id AS _owner')->when($table === 'categories', fn ($q) => $q->orderByRaw('a.parent_id IS NOT NULL'))->orderBy('a.id');
        $rows = [];
        foreach ($query->get() as $r) {
            $old = (array) $r;
            $id = $this->ids[$table][$old['id']] = (string) Str::uuid7();
            $row = array_intersect_key($old, $columns);
            // Diisi kembali setelah semua tabel tersalin.
            isset($row['source_id']) && $row['source_id'] = null;
            $row['id'] = $id;
            $row['household_id'] = $this->homes[$old['_owner']];
            foreach (array_intersect_key(self::REFERENCES, $row) as $column => $to) {
                $row[$column] = $row[$column] === null ? null : ($this->ids[$to][$row[$column]] ?? throw new RuntimeException("$table: $column {$old[$column]} tidak ditemukan"));
            }
            foreach (['created_by', 'done_by'] as $column) {
                if (isset($old[$column], $columns[$column])) {
                    $row[$column] = $this->ids['users'][$old[$column]] ?? null;
                }
            }
            foreach ($flags as $f) {
                isset($row[$f]) && $row[$f] = (bool) $row[$f];
            }
            $rows[] = $row;
        }
        foreach (array_chunk($rows, 200) as $chunk) {
            $this->new->table($table)->insert($chunk);
        }
    }

    /** Sumber transaksi bisa menunjuk tabel yang disalin sesudahnya. */
    private function sources(): void
    {
        foreach ($this->old->table('transactions')->whereNotNull('source_type')->get(['id', 'source_type', 'source_id']) as $t) {
            $source = $this->ids[self::SOURCES[$t->source_type]][$t->source_id] ?? null;
            $this->new->table('transactions')->where('id', $this->ids['transactions'][$t->id])->update(['source_id' => $source]);
        }
    }

    /** Harga pasar dipakai semua keluarga dan bukan data pribadi. */
    private function prices(): void
    {
        foreach ($this->old->table('market_prices')->get() as $r) {
            $this->new->table('market_prices')->insert(['id' => (string) Str::uuid7()] + (array) $r);
        }
    }

    /** Jumlah baris dan total setiap kolom nominal, per tabel dan per keluarga, harus sama persis. */
    private function compare(): void
    {
        $bad = 0;
        $lines = [];
        // 1500.00 dan 1500.0000 adalah nilai yang sama; dibandingkan sebagai teks supaya tidak ada pembulatan.
        $plain = fn ($v) => str_contains((string) $v, '.') ? rtrim(rtrim((string) $v, '0'), '.') : (string) $v;
        foreach ([...self::TABLES, ...array_keys(self::DETAILS)] as $t) {
            $money = $this->new->table('information_schema.columns')->where('table_schema', 'public')->where('table_name', $t)->where('data_type', 'numeric')->orderBy('ordinal_position')->pluck('column_name')->all();
            $sums = fn (string $p, string $quote) => implode(', ', ["COUNT(*) AS jumlah", ...array_map(fn ($c) => "COALESCE(SUM($p$quote$c$quote), 0) AS $quote$c$quote", $money)]);
            [$parent, $key] = self::DETAILS[$t] ?? [null, null];
            foreach ($this->homes as $owner => $home) {
                $before = $parent
                    ? $this->old->table("$t AS a")->join("$parent AS b", 'b.id', '=', "a.$key")->where('b.user_id', $owner)->selectRaw($sums('a.', '`'))->first()
                    : $this->old->table("$t AS a")->where('a.user_id', $owner)->selectRaw($sums('a.', '`'))->first();
                $after = $this->new->table("$t AS a")->where('a.household_id', $home)->selectRaw($sums('a.', '"'))->first();
                $same = array_reduce(['jumlah', ...$money], fn ($ok, $c) => $ok && $plain($before->$c) === $plain($after->$c), true);
                $bad += $same ? 0 : 1;
                $total = $money ? number_format(array_sum(array_map(fn ($c) => (float) $after->$c, $money)), 2, ',', '.') : '-';
                $lines[] = [$t, $owner, $before->jumlah, $after->jumlah, $total, $same ? 'cocok' : 'TIDAK COCOK'];
            }
        }
        $left = $this->new->table('transactions')->whereNotNull('source_type')->whereNull('source_id')->count() - $this->old->table('transactions')->whereNotNull('source_type')->whereNull('source_id')->count();
        $this->table(['Tabel', 'Akun lama', 'Baris lama', 'Baris baru', 'Total nominal', 'Hasil'], $lines);
        if ($bad || $left > 0) {
            throw new RuntimeException($bad ? "$bad pemeriksaan tidak cocok." : "$left transaksi kehilangan sumbernya.");
        }
    }
}
