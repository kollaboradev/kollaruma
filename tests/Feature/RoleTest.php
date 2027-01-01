<?php

namespace Tests\Feature;

use App\Models\HouseholdMember;
use App\Models\Invitation;
use App\Models\Role;
use App\Support\Tenant;
use Database\Factories\UserFactory;
use Illuminate\Support\Facades\DB;
use Tests\FreshDatabase;
use Tests\TestCase;
use Tests\TwoFamilies;

/** Uji wajib 3, 4, 7, dan 8: izin setiap peran, kenaikan peran, pencabutan akses, dan Pemilik terakhir. */
class RoleTest extends TestCase
{
    use FreshDatabase, TwoFamilies;

    protected function setUp(): void
    {
        parent::setUp();
        $this->families('A');
    }

    private function memberId(string $role): string
    {
        return Tenant::as($this->people['A']['owner']->id, fn () => HouseholdMember::where('user_id', $this->people['A'][$role]->id)->value('id'));
    }

    private function roleId(string $key): string
    {
        return Tenant::as($this->people['A']['owner']->id, fn () => Role::where('household_id', $this->ids['A']['household'])->where('key', $key)->value('id'));
    }

    public function test_each_role_can_only_do_what_it_is_allowed_to(): void
    {
        $a = $this->ids['A'];
        $date = today()->toDateString();
        $all = self::ROLES;
        $staff = ['owner', 'manager'];
        // [metode, alamat, isi, peran yang boleh]. Anak memakai pembukuannya sendiri, jadi data bersama tidak ditemukan.
        $cases = [
            ['get', '/', [], $all], ['get', '/transaksi', [], $all], ['get', '/rekening', [], $all], ['get', '/target', [], $all], ['get', '/keluarga', [], $all], ['get', '/profil', [], $all], ['get', '/aktivitas', [], $all],
            ['get', '/analisa', [], ['owner', 'manager', 'member', 'viewer']], ['get', '/laporan', [], ['owner', 'manager', 'member', 'viewer']],
            ['get', '/laporan/excel', [], $staff], ['get', '/transaksi/ekspor', [], $staff],
            ['get', '/rekening/create', [], $staff], ['get', '/aset/create', [], $staff], ['get', '/utang/create', [], $staff], ['get', '/saldo-awal', [], $staff],
            ['get', "/transaksi/{$a['transaction']}/edit", [], $staff], ['get', "/utang/{$a['debt']}", [], ['owner', 'manager', 'member', 'viewer']],
            ['post', '/transaksi', ['type' => 'expense', 'amount' => 5, 'date' => $date, 'account_id' => $a['account'], 'category_id' => $a['category']], ['owner', 'manager', 'member']],
            ['put', '/anggaran', ['month' => today()->format('Y-m'), 'budget' => [$a['category'] => 7000]], $staff],
            ['post', "/utang/{$a['debt']}/bayar", ['principal' => 5, 'interest' => 0, 'date' => $date, 'account_id' => $a['account']], $staff],
            ['post', "/target/{$a['goal']}/alokasi", ['kind' => 'add', 'amount' => 5, 'date' => $date], $staff],
            ['post', "/aset/{$a['asset']}/nilai", ['value' => 6000, 'date' => $date], $staff],
            ['post', '/keluarga/undang', ['email' => 'baru@example.com', 'relationship' => 'other', 'role_id' => $a['role']], $staff],
            ['put', '/keluarga', ['name' => 'Keluarga A'], ['owner']], ['get', '/peran', [], ['owner']], ['get', "/peran/{$a['role']}", [], ['owner']],
            ['put', "/keluarga/akun/{$a['member']}", ['relationship' => 'parent'], ['owner']], ['post', '/peran', ['name' => 'Peran uji'], ['owner']],
            ['delete', "/transaksi/{$a['transaction']}", [], ['manager']],
        ];
        foreach ($cases as [$method, $url, $data, $allowed]) {
            // Hapus: yang tidak berizin mencoba dahulu, terakhir Pengelola.
            foreach ($method === 'delete' ? ['viewer', 'child', 'member', 'manager'] : $all as $role) {
                $this->login('A', $role);
                $r = $method === 'get' ? $this->get($url) : $this->$method($url, $data);
                if (in_array($role, $allowed)) {
                    $this->assertContains($r->getStatusCode(), $method === 'get' ? [200] : [302], "$role $method $url");
                    $method === 'get' || $r->assertSessionHasNoErrors();
                } elseif ($role === 'child' || ($role === 'member' && $url === '/transaksi')) {
                    $this->assertTrue(in_array($r->status(), [403, 404]) || ($r->status() === 302 && session('errors')), "$role $method $url: {$r->status()}");
                } else {
                    $this->assertSame(403, $r->getStatusCode(), "$role $method $url");
                }
            }
        }
    }

    /** Aturan yang sama, langsung ke database tanpa lewat halaman. */
    public function test_database_enforces_the_same_permissions(): void
    {
        $a = $this->ids['A'];
        $tx = fn (array $x = []) => $x + ['id' => self::anyId(), 'household_id' => $a['household'], 'created_by' => Tenant::userId(), 'date' => today()->toDateString(), 'type' => 'expense', 'amount' => 1, 'account_id' => $a['account'], 'category_id' => $a['category']];
        foreach (['member', 'child', 'viewer'] as $role) {
            Tenant::act($this->people['A'][$role]->id);
            foreach (['transactions' => $a['transaction'], 'accounts' => $a['account'], 'debts' => $a['debt'], 'assets' => $a['asset'], 'goals' => $a['goal'], 'investments' => $a['investment']] as $table => $id) {
                $this->assertDenied(fn () => DB::table($table)->where('id', $id)->update(['updated_at' => now()]), "$role mengubah $table");
                $this->assertDenied(fn () => DB::table($table)->where('id', $id)->delete(), "$role menghapus $table");
            }
            $this->assertDenied(fn () => DB::table('budgets')->where('household_id', $a['household'])->whereNull('private_to')->update(['amount' => 1]), "$role mengubah anggaran");
        }
        foreach (['child', 'viewer'] as $role) {
            Tenant::act($this->people['A'][$role]->id);
            $this->assertDenied(fn () => (int) DB::table('transactions')->insert($tx()), "$role menambah transaksi bersama");
        }
        // Anggota: menambah, lalu hanya mengubah dan menghapus buatannya sendiri, dan tidak bisa mengaku sebagai orang lain.
        $member = $this->people['A']['member']->id;
        Tenant::act($member);
        $own = $tx();
        DB::table('transactions')->insert($own);
        $this->assertSame(1, DB::table('transactions')->where('id', $own['id'])->update(['amount' => 2]));
        $this->assertDenied(fn () => (int) DB::table('transactions')->insert($tx(['created_by' => $this->people['A']['owner']->id])), 'Mengaku sebagai Pemilik');
        $this->assertDenied(fn () => DB::table('transactions')->where('id', $own['id'])->update(['created_by' => $this->people['A']['owner']->id]), 'Mengganti pencatat');
        $this->assertSame(1, DB::table('transactions')->where('id', $own['id'])->delete());
        // Anak: hanya melihat pembukuannya sendiri.
        Tenant::act($this->people['A']['child']->id);
        $this->assertSame([$a['child_account']], DB::table('accounts')->pluck('id')->all());
        $this->assertSame(["Jajan A"], DB::table('transactions')->pluck('description')->all());
    }

    public function test_nobody_can_raise_their_own_role(): void
    {
        $owner = $this->roleId('owner');
        foreach (['child', 'manager', 'member', 'viewer'] as $role) {
            $me = $this->memberId($role);
            $this->login('A', $role);
            $this->put("/keluarga/akun/$me", ['role_id' => $owner])->assertForbidden();
            $this->put("/peran/{$this->roleId($role)}", ['permission' => ['roles.manage' => 'all']])->assertForbidden();
            Tenant::act($this->people['A'][$role]->id);
            foreach (['role_id' => $owner, 'is_child' => false, 'status' => 'suspended'] as $column => $value) {
                $this->assertDenied(fn () => DB::table('household_members')->where('id', $me)->where($column, '!=', $value)->update([$column => $value]), "$role mengubah $column sendiri");
            }
            $permission = DB::table('permissions')->where('key', 'roles.manage')->value('id');
            $this->assertDenied(fn () => (int) DB::table('role_permissions')->insert(['household_id' => $this->ids['A']['household'], 'role_id' => $this->roleId($role), 'permission_id' => $permission]), "$role memberi izin sendiri");
        }
        // Pengelola tidak bisa mengundang Pemilik, atau peran yang izinnya melebihi miliknya.
        $strong = Tenant::as($this->people['A']['owner']->id, function () {
            $role = (new Role)->forceFill(['household_id' => $this->ids['A']['household'], 'name' => 'Bendahara']);
            $role->save();
            DB::table('role_permissions')->insert(['household_id' => $role->household_id, 'role_id' => $role->id, 'permission_id' => DB::table('permissions')->where('key', 'members.manage')->value('id')]);

            return $role->id;
        });
        $this->login('A', 'manager');
        foreach ([$owner, $strong] as $id) {
            $this->post('/keluarga/undang', ['email' => 'x@example.com', 'relationship' => 'other', 'role_id' => $id])->assertSessionHasErrorsIn('invite', 'role_id');
            $this->assertDenied(function () use ($id) { Invitation::make('x@example.com', Role::findOrFail($id), 'other', 'token'); return 1; }, 'Undangan melebihi izin langsung ke database');
        }
        // Peran khusus dengan "Kelola anggota" pun tidak bisa menunjuk Pemilik atau memberi izin yang tidak ia miliki.
        $helper = UserFactory::join($this->people['A']['owner'], $strong);
        Tenant::act($helper->id);
        $this->assertDenied(fn () => DB::table('household_members')->where('id', $this->memberId('viewer'))->update(['role_id' => $owner]), 'Menunjuk Pemilik');
        $this->assertDenied(fn () => DB::table('household_members')->where('id', $this->memberId('viewer'))->update(['role_id' => $this->roleId('manager')]), 'Memberi izin melebihi miliknya');
        $this->assertDenied(fn () => DB::table('household_members')->where('id', $this->memberId('owner'))->update(['status' => 'suspended']), 'Menonaktifkan Pemilik');
    }

    public function test_custom_role_changes_apply_immediately(): void
    {
        $this->login('A', 'owner');
        $this->post('/peran', ['name' => 'Kasir', 'from' => $this->roleId('member')])->assertSessionHasNoErrors();
        $role = Role::firstWhere('name', 'Kasir');
        $this->put("/keluarga/akun/{$this->memberId('viewer')}", ['role_id' => $role->id])->assertSessionHasNoErrors();
        $tx = ['type' => 'expense', 'amount' => 5, 'date' => today()->toDateString(), 'account_id' => $this->ids['A']['account'], 'category_id' => $this->ids['A']['category']];
        $this->login('A', 'viewer');
        $this->post('/transaksi', $tx)->assertRedirect()->assertSessionHasNoErrors();
        $this->login('A', 'owner');
        // Saldo tidak bisa dibuka tanpa izin melihat transaksi.
        $this->put("/peran/{$role->id}", ['name' => 'Kasir', 'permission' => ['accounts.view' => 'all']])->assertSessionHasErrors('permission');
        $this->put("/peran/{$role->id}", ['name' => 'Kasir', 'permission' => ['transactions.view' => 'own']])->assertSessionHasNoErrors();
        $this->login('A', 'viewer');
        $this->post('/transaksi', $tx)->assertForbidden();
        // Tanpa izin data bersama, yang terbuka hanya pembukuannya sendiri yang masih kosong.
        $this->get('/rekening')->assertOk()->assertDontSee('Bank A');
        $this->get('/')->assertOk()->assertDontSee('Bank A');
        $this->get('/transaksi?month=')->assertOk()->assertDontSee('Rahasia A');
        // Peran bawaan bisa dikembalikan, dan peran Pemilik tidak bisa diubah.
        $this->login('A', 'owner');
        $this->put("/peran/{$this->roleId('member')}", ['permission' => []])->assertSessionHasNoErrors();
        $this->assertSame(0, DB::table('role_permissions')->where('role_id', $this->roleId('member'))->count());
        $this->post("/peran/{$this->roleId('member')}/awal")->assertSessionHasNoErrors();
        $this->assertSame(DB::table('default_role_permissions')->where('role_key', 'member')->count(), DB::table('role_permissions')->where('role_id', $this->roleId('member'))->count());
        $this->put("/peran/{$this->roleId('owner')}", ['permission' => []])->assertNotFound();
        $this->assertDenied(fn () => DB::table('role_permissions')->where('role_id', $this->roleId('owner'))->delete(), 'Mengurangi izin Pemilik');
    }

    public function test_removed_and_suspended_members_lose_access_while_logged_in(): void
    {
        foreach (['member' => 'removed', 'viewer' => 'suspended'] as $role => $status) {
            $id = $this->memberId($role);
            $user = $this->login('A', $role);
            $this->get('/transaksi')->assertOk();
            Tenant::as($this->people['A']['owner']->id, fn () => HouseholdMember::find($id)->forceFill(['status' => $status])->save());
            // Sesi yang sama, tanpa keluar dahulu.
            $this->get('/transaksi')->assertRedirect('/mulai');
            $this->get("/utang/{$this->ids['A']['debt']}")->assertRedirect('/mulai');
            $this->post('/transaksi', ['type' => 'expense', 'amount' => 5])->assertRedirect('/mulai');
            $this->postJson('/analisa/simulasi', [])->assertForbidden();
            $this->get('/mulai')->assertOk();
            Tenant::act($user->id);
            foreach (['transactions', 'accounts', 'categories', 'household_members', 'audit_logs'] as $table) {
                $this->assertSame(0, DB::table($table)->when($table !== 'categories' && $table !== 'household_members', fn ($q) => $q->whereNull('private_to'))->when($table === 'household_members', fn ($q) => $q->where('user_id', '!=', $user->id))->when($table === 'categories', fn ($q) => $q->whereNotIn('id', DB::table('transactions')->select('category_id')))->count(), "$status masih membaca $table");
            }
        }
        // Yang dikeluarkan masih bisa mengekspor data pribadinya, tetapi tidak bisa mengubahnya di keluarga lama.
        $user = $this->login('A', 'member');
        $this->assertSame(['Pribadi member A'], DB::table('accounts')->pluck('name')->all());
        $this->session(['auth.password_confirmed_at' => time()]);
        $this->get('/profil/ekspor')->assertOk()->assertDontSee('data bersama');
        $file = $this->post('/profil/ekspor')->assertOk()->getFile()->getPathname();
        $zip = new \ZipArchive;
        $zip->open($file);
        $json = $zip->getFromName('data.json');
        $this->assertStringContainsString('Belanja Pribadi member A', $json);
        $this->assertStringNotContainsString('Rahasia A', $json);
        $this->assertStringNotContainsString('Bank A', $json);
        $this->assertDenied(fn () => DB::table('accounts')->update(['name' => 'X']), 'Mengubah setelah dikeluarkan');
        // Catatan bersama tetap ada.
        $this->assertSame(1, Tenant::as($this->people['A']['owner']->id, fn () => DB::table('transactions')->where('id', $this->ids['A']['transaction'])->count()));
    }

    public function test_the_last_owner_always_stays(): void
    {
        $id = $this->memberId('owner');
        $this->login('A', 'owner');
        foreach ([['role_id' => $this->roleId('manager')], ['status' => 'suspended'], ['status' => 'removed']] as $change) {
            $this->put("/keluarga/akun/$id", $change)->assertSessionHasErrors('member');
        }
        $this->session(['auth.password_confirmed_at' => time()]);
        $this->post('/keluarga/keluar')->assertSessionHasErrors('leave');
        $this->delete('/profil/hapus', ['confirm' => 'HAPUS'])->assertSessionHasErrors('confirm');
        foreach ([['status' => 'removed'], ['role_id' => $this->roleId('viewer')]] as $change) {
            try {
                DB::transaction(fn () => DB::table('household_members')->where('id', $id)->update($change));
                $this->fail('Pemilik terakhir bisa diubah langsung di database');
            } catch (\Illuminate\Database\QueryException $e) {
                $this->assertSame('KN001', $e->getCode());
            }
        }
        $this->assertDenied(fn () => DB::table('household_members')->where('id', $id)->delete(), 'Menghapus baris Pemilik');
        // Setelah ada Pemilik lain, yang pertama boleh keluar.
        $this->put("/keluarga/akun/{$this->memberId('manager')}", ['role_id' => $this->roleId('owner')])->assertSessionHasNoErrors();
        $this->post('/keluarga/keluar')->assertRedirect('/mulai');
        $this->get('/')->assertRedirect('/mulai');
        $this->login('A', 'manager');
        $this->get('/peran')->assertOk();
    }
}
