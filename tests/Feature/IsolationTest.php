<?php

namespace Tests\Feature;

use App\Support\Access;
use App\Support\Tenant;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Route;
use Illuminate\Support\Str;
use Tests\FreshDatabase;
use Tests\TestCase;
use Tests\TwoFamilies;

/** Uji wajib 1 dan 2: data keluarga B tertutup untuk semua peran di keluarga A, lewat halaman maupun langsung di database. */
class IsolationTest extends TestCase
{
    use FreshDatabase, TwoFamilies;

    protected function setUp(): void
    {
        parent::setUp();
        $this->families();
    }

    /** @return string[] semua tabel yang memuat data satu keluarga */
    private function tables(): array
    {
        return DB::table('information_schema.columns')->where('table_schema', 'public')->where('column_name', 'household_id')->orderBy('table_name')->pluck('table_name')->all();
    }

    public function test_every_table_has_forced_rules_for_all_actions(): void
    {
        $tables = [...$this->tables(), 'households', 'users', 'profiles', 'sessions', 'password_reset_tokens'];
        $this->assertGreaterThan(25, count($tables));
        foreach ($tables as $t) {
            $row = DB::selectOne('SELECT relrowsecurity AS on, relforcerowsecurity AS forced FROM pg_class WHERE oid = ?::regclass', [$t]);
            if (in_array($t, ['sessions', 'password_reset_tokens'])) {
                continue; // Tidak memuat data keuangan; dipakai sebelum pengguna dikenali.
            }
            $this->assertSame([true, true], [$row->on, $row->forced], "$t belum memakai Row Level Security");
            // Aksi tanpa aturan berarti ditolak. Yang tidak boleh terjadi: aturan terbuka tanpa syarat.
            foreach (DB::select("SELECT cmd, qual, with_check FROM pg_policies WHERE tablename = ? AND 'kollaruma_app' = ANY (roles)", [$t]) as $p) {
                if ($t === 'users' && $p->cmd === 'INSERT') {
                    continue; // Pendaftaran: siapa pun boleh membuat akunnya, tetapi tidak bisa membaca akun lain.
                }
                $this->assertNotSame('true', $p->cmd === 'INSERT' ? $p->with_check : $p->qual, "$t {$p->cmd} terbuka");
                if ($p->cmd === 'INSERT') {
                    $this->assertNotNull($p->with_check, "$t INSERT tanpa WITH CHECK");
                }
            }
        }
        // household_id wajib terisi, punya foreign key, dan punya index.
        foreach ($this->tables() as $t) {
            $this->assertSame('NO', DB::table('information_schema.columns')->where('table_schema', 'public')->where('table_name', $t)->where('column_name', 'household_id')->value('is_nullable'), $t);
            $this->assertNotEmpty(DB::select("SELECT 1 FROM pg_constraint WHERE conrelid = ?::regclass AND contype = 'f' AND confrelid = 'households'::regclass", [$t]), "$t tanpa foreign key ke keluarga");
            $this->assertNotEmpty(DB::select("SELECT 1 FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = i.indkey[0] WHERE i.indrelid = ?::regclass AND a.attname = 'household_id'", [$t]), "$t tanpa index keluarga");
        }
        $role = DB::selectOne('SELECT rolsuper, rolbypassrls FROM pg_roles WHERE rolname = current_user');
        $this->assertSame([false, false], [$role->rolsuper, $role->rolbypassrls], 'Aplikasi memakai akun admin database');
    }

    public function test_database_refuses_everything_from_another_family(): void
    {
        [$a, $b] = [$this->ids['A']['household'], $this->ids['B']['household']];
        $rows = Tenant::as($this->people['B']['owner']->id, fn () => collect($this->tables())->mapWithKeys(fn ($t) => [$t => (array) DB::table($t)->where('household_id', $b)->first()])->all());
        $empty = array_keys(array_filter($rows, fn ($r) => ! $r));
        $this->assertSame([], array_diff($empty, ['asset_depreciations', 'financial_profiles', 'investment_prices', 'net_worth_snapshots', 'plan_checks', 'invitations']), 'Tabel tanpa data contoh');
        foreach (self::ROLES as $role) {
            Tenant::act($this->people['A'][$role]->id);
            $this->assertSame(0, DB::table('households')->where('id', $b)->count());
            $this->assertSame(0, DB::table('users')->where('id', '!=', Tenant::userId())->count(), 'Akun orang lain terbaca');
            $this->assertSame(0, DB::table('profiles')->whereIn('id', array_map(fn ($u) => $u->id, $this->people['B']))->count());
            foreach ($this->tables() as $t) {
                $this->assertSame(0, DB::table($t)->where('household_id', $b)->count(), "$role A membaca $t B");
                $this->assertDenied(fn () => DB::table($t)->where('household_id', $b)->delete(), "$role A menghapus $t B");
                $this->assertDenied(fn () => DB::table($t)->where('household_id', $b)->update(['household_id' => $a]), "$role A memindahkan $t B");
                $this->assertDenied(fn () => DB::table($t)->where('household_id', $a)->update(['household_id' => $b]), "$role A mengirim $t ke B");
                if ($rows[$t]) {
                    $new = array_merge($rows[$t], array_key_exists('id', $rows[$t]) ? ['id' => self::anyId()] : []);
                    $this->assertDenied(fn () => (int) DB::table($t)->insert($new), "$role A menambah $t B");
                }
            }
        }
    }

    public function test_relations_cannot_cross_families(): void
    {
        [$a, $b] = [$this->ids['A'], $this->ids['B']];
        Tenant::act($this->people['A']['owner']->id);
        $tx = ['household_id' => $a['household'], 'created_by' => Tenant::userId(), 'date' => today()->toDateString(), 'type' => 'expense', 'amount' => 1, 'account_id' => $a['account'], 'category_id' => $a['category']];
        DB::table('transactions')->insert(['id' => self::anyId()] + $tx);
        foreach (['account_id' => $b['account'], 'category_id' => $b['category'], 'beneficiary_id' => $b['beneficiary'], 'to_account_id' => $b['account']] as $column => $foreign) {
            $this->assertDenied(fn () => (int) DB::table('transactions')->insert(['id' => self::anyId(), $column => $foreign] + $tx), "Transaksi A memakai $column B");
            $this->assertDenied(fn () => DB::table('transactions')->where('id', $a['transaction'])->update([$column => $foreign]), "Transaksi A diubah ke $column B");
        }
        $this->assertDenied(fn () => (int) DB::table('goal_entries')->insert(['household_id' => $a['household'], 'goal_id' => $b['goal'], 'date' => today()->toDateString(), 'amount' => 1]), 'Setoran ke target B');
        $this->assertDenied(fn () => (int) DB::table('debt_payments')->insert(['household_id' => $a['household'], 'debt_id' => $b['debt'], 'account_id' => $a['account'], 'date' => today()->toDateString(), 'principal' => 1, 'interest' => 0]), 'Pembayaran utang B');
        $this->assertDenied(fn () => DB::table('household_members')->where('household_id', $a['household'])->where('user_id', $this->people['A']['member']->id)->update(['role_id' => $b['role']]), 'Peran dari B');
    }

    /** Setiap rute yang memakai ID diisi ID keluarga B. Jawabannya harus sama persis dengan ID yang tidak ada. */
    public function test_ids_of_another_family_are_not_found_on_every_route(): void
    {
        $kinds = [
            'ledger' => 'ledger', 'members' => 'person', 'assets' => 'asset', 'investments' => 'investment', 'categories' => 'category', 'beneficiaries' => 'beneficiary', 'accounts' => 'account', 'credit' => 'card',
            'recurring' => 'recurring', 'goals' => 'goal', 'transactions' => 'transaction', 'debts' => 'debt', 'roles' => 'role',
        ];
        $seconds = ['trade' => 'trade', 'payment' => ['credit' => 'credit', 'debts' => 'payment'], 'entry' => 'entry', 'transaction' => 'transaction'];
        $tested = 0;
        $before = $this->fingerprint('B');
        foreach (['owner', 'viewer'] as $role) {
            $this->login('A', $role);
            foreach (Route::getRoutes() as $route) {
                $name = (string) $route->getName();
                $params = $route->parameterNames();
                if (! $params || in_array($params[0], ['token', 'hash', 'slug', 'code', 'key']) || ! in_array('household', $route->gatherMiddleware())) {
                    continue;
                }
                $group = explode('.', $name)[0];
                $first = match ($name) { 'family.member.update' => 'member', 'family.revoke' => 'member', default => $kinds[$group] ?? $this->fail("Rute $name belum ikut diuji") };
                $values = [$this->ids['B'][$first]];
                if (isset($params[1])) {
                    $second = $seconds[$params[1]];
                    $values[] = $this->ids['B'][is_array($second) ? $second[$group] : $second];
                }
                $method = array_values(array_diff($route->methods(), ['HEAD', 'PATCH']))[0];
                $url = fn (array $v) => '/'.Str::of($route->uri())->replaceMatches('/\{\w+\}/', function () use (&$v) { return array_shift($v); });
                $theirs = $this->call($method, $url($values));
                $nothing = $this->call($method, $url(array_map(fn () => self::anyId(), $values)));
                $this->assertContains($theirs->status(), $role === 'owner' ? [404] : [403, 404], "$role $method $name");
                $this->assertSame($nothing->status(), $theirs->status(), "$name membocorkan bahwa datanya ada");
                $tested++;
            }
        }
        $this->assertGreaterThan(80, $tested);
        $this->assertSame($before, $this->fingerprint('B'));
    }

    /** Jumlah dan isi semua baris keluarga ini, dibaca oleh pemiliknya sendiri. */
    private function fingerprint(string $f): string
    {
        return Tenant::as($this->people[$f]['owner']->id, fn () => md5(json_encode(array_map(fn ($t) => DB::table($t)->where('household_id', $this->ids[$f]['household'])->when($t === 'role_permissions', fn ($q) => $q->orderBy('id'), fn ($q) => $q->orderBy('id'))->get(), array_diff($this->tables(), ['audit_logs'])))));
    }

    public function test_forms_reject_ids_of_another_family(): void
    {
        $this->login('A', 'owner');
        [$a, $b] = [$this->ids['A'], $this->ids['B']];
        $tx = ['type' => 'expense', 'amount' => 10, 'date' => today()->toDateString(), 'account_id' => $a['account'], 'category_id' => $a['category']];
        // household_id dari browser diabaikan.
        $this->post('/transaksi', $tx + ['household_id' => $b['household'], 'private_to' => $this->people['B']['owner']->id, 'created_by' => $this->people['B']['owner']->id, 'description' => 'Uji kirim'])->assertSessionHasNoErrors();
        $row = DB::table('transactions')->where('description', 'Uji kirim')->first();
        $this->assertSame([$a['household'], null, $this->people['A']['owner']->id], [$row->household_id, $row->private_to, $row->created_by]);
        $this->post('/transaksi', ['account_id' => $b['account']] + $tx)->assertSessionHasErrors('account_id');
        $this->post('/transaksi', ['category_id' => $b['category']] + $tx)->assertSessionHasErrors('category_id');
        $this->post('/transaksi', ['beneficiary_id' => $b['beneficiary']] + $tx)->assertSessionHasErrors('beneficiary_id');
        $this->post('/transaksi', ['type' => 'transfer', 'to_account_id' => $b['account']] + $tx)->assertSessionHasErrors('to_account_id');
        $this->post("/utang/{$a['debt']}/bayar", ['principal' => 5, 'date' => today()->toDateString(), 'account_id' => $b['account']])->assertSessionHasErrors('account_id');
        $this->post('/pembukuan', ['book' => $this->people['B']['child']->id])->assertSessionHasErrors('book');
        $this->put('/anggaran', ['month' => today()->format('Y-m'), 'budget' => [$b['category'] => 5]]);
        $this->assertSame(0, DB::table('budgets')->where('category_id', $b['category'])->count());
        $this->put('/saldo-awal', ['date' => today()->toDateString(), 'accounts' => [$b['account'] => 5]]);
        $this->assertSame('1000000.00', Tenant::as($this->people['B']['owner']->id, fn () => DB::table('accounts')->where('id', $b['account'])->value('opening_balance')));
    }

    public function test_pages_exports_search_and_analysis_never_contain_another_family(): void
    {
        foreach (['owner', 'member', 'viewer', 'child'] as $role) {
            $this->login('A', $role);
            foreach (['/', '/transaksi?month=&q=Rahasia', '/transaksi?month=&account='.$this->ids['B']['account'], '/rekening', '/kategori', '/anggaran', '/aset', '/investasi', '/utang', '/target', '/rutin', '/analisa', '/laporan', '/laporan/buku-besar?akun=semua', '/keluarga', '/aktivitas', '/profil'] as $url) {
                $r = $this->get($url);
                $this->assertContains($r->status(), [200, 403], "$role $url");
                $html = $r->getContent();
                foreach (['Rahasia B', 'Bank B', 'Utang B', 'Aset B', 'Dana B', 'Target B', 'Keluarga B', 'owner.b@', 'Owner B', $this->ids['B']['household']] as $secret) {
                    $this->assertStringNotContainsString($secret, $html, "$role membaca $secret di $url");
                }
            }
        }
        $this->login('A', 'owner');
        $files = $this->get('/transaksi/ekspor?month=')->assertOk()->streamedContent().$this->get('/laporan/excel')->assertOk()->getContent();
        $this->session(['auth.password_confirmed_at' => time()]);
        foreach ([1, 0] as $shared) {
            $files .= $this->unzip($this->post('/profil/ekspor', ['shared' => $shared])->assertOk()->getFile()->getPathname());
        }
        $this->assertStringContainsString('Rahasia A', $files);
        foreach (['Rahasia B', 'Bank B', $this->ids['B']['household'], $this->ids['B']['account']] as $secret) {
            $this->assertStringNotContainsString($secret, $files);
        }
        $this->login('A', 'member');
        $this->session(['auth.password_confirmed_at' => time()]);
        $this->post('/profil/ekspor', ['shared' => 1])->assertForbidden();
        $this->get('/transaksi/ekspor?month=')->assertForbidden();
    }

    private function unzip(string $path): string
    {
        $zip = new \ZipArchive;
        $this->assertTrue($zip->open($path));
        $all = '';
        for ($i = 0; $i < $zip->numFiles; $i++) {
            $all .= $zip->getFromIndex($i);
        }

        return $all;
    }

    public function test_every_household_route_has_a_permission(): void
    {
        $count = 0;
        foreach (Route::getRoutes() as $route) {
            $middleware = $route->gatherMiddleware();
            if (in_array('household', $middleware)) {
                $this->assertNotNull(Access::forRoute($route->getName()), "Rute {$route->uri()} belum punya izin");
                $this->assertContains('verified', $middleware);
                $count++;
            } elseif (! in_array('auth', $middleware) && ! collect($middleware)->contains(fn ($m) => is_string($m) && str_starts_with($m, 'auth:'))) {
                // Rute terbuka harus terdaftar di sini supaya tidak ada yang lolos tanpa sengaja.
                $this->assertContains($route->uri(), ['up', 'manifest.webmanifest', 'masuk', 'daftar', 'lupa-sandi', 'sandi-baru', 'sandi-baru/{token}', 'masuk/kode', 'undangan/{token}'], $route->uri());
            }
        }
        $this->assertGreaterThan(120, $count);
    }

    public function test_no_identity_means_no_data(): void
    {
        Tenant::act(null);
        foreach ([...$this->tables(), 'households', 'users', 'profiles'] as $t) {
            $this->assertSame(0, DB::table($t)->count(), $t);
        }
    }
}
