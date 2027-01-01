<?php

namespace Tests\Feature;

use App\Models\HouseholdMember;
use App\Services\Consultant\Narrator;
use App\Services\NetWorth;
use App\Support\Tenant;
use Illuminate\Support\Facades\DB;
use Tests\FreshDatabase;
use Tests\TestCase;
use Tests\TwoFamilies;

/** Uji wajib 5 dan 9: rekening pribadi tertutup bagi pasangan, dan ganti akun menampilkan orang yang benar. */
class PrivacyTest extends TestCase
{
    use FreshDatabase, TwoFamilies;

    protected function setUp(): void
    {
        parent::setUp();
        $this->families('A');
    }

    public function test_private_accounts_are_invisible_to_the_spouse(): void
    {
        $id = $this->ids['A']['private_manager'];
        $tx = Tenant::as($this->people['A']['manager']->id, fn () => DB::table('transactions')->where('account_id', $id)->value('id'));
        foreach (['owner', 'member', 'viewer', 'child'] as $role) {
            $user = $this->login('A', $role);
            $this->assertSame([0, 0], [DB::table('accounts')->where('id', $id)->count(), DB::table('transactions')->where('id', $tx)->count()], $role);
            $this->assertSame(0, DB::table('audit_logs')->where('private_to', $this->people['A']['manager']->id)->count());
            $this->assertDenied(fn () => DB::table('transactions')->where('id', $tx)->update(['amount' => 1]), $role);
            $urls = ['/', '/transaksi?month=', '/transaksi?month=&q=Belanja', "/transaksi?month=&account=$id", '/rekening', '/target', '/aktivitas', '/keluarga'];
            if ($role !== 'child') {
                array_push($urls, '/analisa', '/laporan', '/laporan/posisi-keuangan', '/laporan/arus-kas', '/laporan/buku-besar?akun=semua', '/akun');
            }
            foreach ($urls as $url) {
                $html = $this->get($url)->assertOk()->getContent();
                // ID yang diketik di alamat boleh tampil lagi di tautannya sendiri.
                foreach (['Pribadi manager A', '7.777.000', '7.774.000', ...(str_contains($url, $id) ? [] : [$id])] as $secret) {
                    $this->assertStringNotContainsString($secret, $html, "$role membaca $secret di $url");
                }
            }
            $this->get("/transaksi/$tx/edit")->assertStatus($role === 'viewer' ? 403 : 404);
            $this->post('/pembukuan', ['book' => $this->people['A']['manager']->id])->assertSessionHasErrors('book');
            Tenant::act($user->id);
        }
    }

    public function test_private_money_stays_out_of_family_totals_unless_the_total_is_shared(): void
    {
        $this->login('A', 'owner');
        $worth = app(NetWorth::class)->current(book())['net_worth'];
        $this->assertLessThan(1000000.0, $worth); // Tiga rekening pribadi masing-masing 7.774.000 tidak ikut.
        $this->assertNull(DB::selectOne('SELECT app.shared_private_total() AS t')->t);
        $this->privateAccount($this->people['A']['manager'], 'Kejutan', 500000, share: true);
        Tenant::act($this->people['A']['owner']->id);
        $this->assertSame($worth, app(NetWorth::class)->current(book())['net_worth']);
        $this->assertSame(497000.0, (float) DB::selectOne('SELECT app.shared_private_total() AS t')->t);
        $this->get('/')->assertSee('497.000')->assertDontSee('Kejutan');
        // Orang yang tidak boleh melihat saldo keluarga juga tidak melihat totalnya.
        $this->login('A', 'child');
        $this->assertNull(DB::selectOne('SELECT app.shared_private_total() AS t')->t);
    }

    public function test_moving_money_to_a_private_account_hides_the_destination(): void
    {
        $a = $this->ids['A'];
        $this->login('A', 'manager');
        $this->post('/transaksi', ['type' => 'transfer', 'amount' => 20000, 'fee' => 500, 'date' => today()->toDateString(), 'account_id' => $a['account'], 'to_account_id' => $a['private_manager'], 'description' => 'Kado ulang tahun'])->assertSessionHasNoErrors();
        $pair = DB::table('transactions')->where('source_type', 'private_transfer')->get();
        $this->assertCount(2, $pair);
        $this->get('/laporan/posisi-keuangan')->assertOk()->assertDontSee('tidak seimbang');
        $this->login('A', 'owner');
        $this->assertSame(['Dana ke rekening pribadi'], DB::table('transactions')->where('source_type', 'private_transfer')->pluck('description')->all());
        $this->get('/transaksi')->assertSee('Dana ke rekening pribadi')->assertDontSee('Kado ulang tahun')->assertDontSee('Pribadi manager A');
        $shared = $pair->firstWhere('private_to', null)->id;
        $this->assertDenied(fn () => DB::table('transactions')->where('id', $shared)->delete(), 'Pasangan menghapus satu sisi pemindahan');
        // Tidak bisa menaruh uang ke rekening pribadi orang lain.
        $this->post('/transaksi', ['type' => 'transfer', 'amount' => 1, 'date' => today()->toDateString(), 'account_id' => $a['account'], 'to_account_id' => $a['private_manager']])->assertSessionHasErrors('to_account_id');
        $this->login('A', 'manager');
        $this->delete("/transaksi/$shared")->assertSessionHasNoErrors();
        $this->assertSame(0, DB::table('transactions')->where('source_type', 'private_transfer')->count());
    }

    public function test_analysis_and_ai_only_use_the_open_book(): void
    {
        config(['analysis_ai.enabled' => true, 'analysis_ai.key' => 'uji']);
        $fake = new class extends Narrator
        {
            public array $sent = [];

            protected function ask(array $payload): array
            {
                $this->sent[] = json_encode($payload);

                return ['kesimpulan' => 'Baik.', 'penyebab' => 'Baik.', 'langkah' => [], 'penutup' => 'Baik.'];
            }
        };
        $this->app->instance(Narrator::class, $fake);
        $this->login('A', 'owner');
        $this->postJson('/analisa/penjelasan')->assertOk();
        // Orang lain dan pembukuan lain tidak memakai jawaban yang sudah tersimpan.
        $this->login('A', 'manager');
        $this->postJson('/analisa/penjelasan')->assertOk();
        $this->post('/pembukuan', ['book' => $this->people['A']['manager']->id, 'to' => 'analysis'])->assertRedirect('/analisa');
        $this->get('/analisa')->assertOk();
        $this->postJson('/analisa/penjelasan')->assertOk();
        $this->assertCount(3, $fake->sent);
        $this->assertStringNotContainsString('777', $fake->sent[0]);
        $this->assertSame($fake->sent[0], $fake->sent[1]);
        $this->assertNotSame($fake->sent[1], $fake->sent[2]);
        foreach ($fake->sent as $text) {
            $this->assertDoesNotMatchRegularExpression('/Owner|Manager|Keluarga A|example\.com|Bank A|Pribadi manager/', $text);
        }
    }

    public function test_parents_see_the_child_book_and_the_child_is_told(): void
    {
        $kid = $this->people['A']['child'];
        foreach (['owner' => true, 'manager' => true, 'member' => false, 'viewer' => false] as $role => $sees) {
            $this->login('A', $role);
            $r = $this->post('/pembukuan', ['book' => $kid->id]);
            $sees ? $r->assertRedirect('/') : $r->assertSessionHasErrors('book');
            $this->assertSame($sees ? 1 : 0, DB::table('accounts')->where('id', $this->ids['A']['child_account'])->count(), $role);
            if ($sees) {
                $this->get('/rekening')->assertSee('Uang saku A');
                $this->get('/transaksi?month=')->assertSee('Jajan A')->assertDontSee('Rahasia A');
            }
        }
        $this->login('A', 'child');
        $this->get('/')->assertOk()->assertSee('Orang tuamu bisa melihat')->assertSee('Uang saku')->assertSee('Sepeda A')->assertSee('49.500')->assertDontSee('Bank A')->assertDontSee('Kekayaan bersih');
        $tx = ['type' => 'expense', 'amount' => 500, 'date' => today()->toDateString(), 'account_id' => $this->ids['A']['child_account'], 'category_id' => $this->ids['A']['category'], 'description' => 'Es teh'];
        $this->post('/transaksi', $tx)->assertSessionHasNoErrors();
        $this->assertSame($kid->id, DB::table('transactions')->where('description', 'Es teh')->value('private_to'));
        // Saldo tidak cukup: pesannya menyebut saldo miliknya sendiri saja.
        $this->post('/transaksi', ['amount' => 90000] + $tx)->assertSessionHasErrors('account_id');
    }

    /** Menurunkan orang dewasa menjadi Anak tidak membuka data pribadinya. */
    public function test_an_adult_cannot_be_turned_into_a_child_to_open_private_data(): void
    {
        $this->login('A', 'owner');
        $member = HouseholdMember::where('user_id', $this->people['A']['manager']->id)->first();
        $this->put("/keluarga/akun/{$member->id}", ['role_id' => book()->roles()->where('key', 'child')->value('id')])->assertSessionHasNoErrors();
        $this->assertFalse($member->fresh()->is_child);
        $this->assertDenied(fn () => DB::table('household_members')->where('id', $member->id)->update(['is_child' => true]), 'Menandai orang dewasa sebagai anak');
        $this->assertSame(0, DB::table('accounts')->where('private_to', $this->people['A']['manager']->id)->count());
    }

    public function test_switching_accounts_on_one_device_shows_the_right_person(): void
    {
        $this->people['A']['member']->profile()->update(['nickname' => null]);
        $seen = [];
        foreach (['owner' => 'Owner A', 'child' => 'Child A', 'manager' => 'Manager A'] as $role => $name) {
            $this->post('/masuk', ['email' => $this->people['A'][$role]->email, 'password' => 'password'])->assertRedirect('/');
            $r = $this->get('/')->assertOk()->assertSee(", $name", false)->assertSee('Keluarga A, ');
            $this->assertStringContainsString('no-store', $r->headers->get('Cache-Control'));
            // Penanda pemilik penyimpanan browser: berbeda pengguna berarti isinya dihapus dahulu.
            $r->assertSee('const who = \''.$this->people['A'][$role]->id.'\'', false);
            foreach ($seen as $other) {
                $r->assertDontSee(", $other", false);
            }
            $seen[] = $name;
            $this->post('/keluar')->assertRedirect();
            $this->assertGuest();
            $this->get('/')->assertRedirect('/masuk');
            $this->assertSame(0, DB::table('accounts')->count());
        }
        // Sesi di database dihapus dan pembukuan yang dibuka tidak terbawa ke pengguna berikutnya.
        $this->assertNull(session('book'));
    }

    public function test_greeting_uses_nickname_then_full_name_then_nothing(): void
    {
        $user = $this->login('A', 'owner');
        $user->profile->update(['nickname' => 'Rina', 'full_name' => 'Rina Contoh']);
        $this->login('A', 'owner');
        $this->get('/')->assertSee('</span>, Rina</h1>', false);
        $user->profile->update(['nickname' => null]);
        $this->login('A', 'owner');
        $this->get('/')->assertSee('</span>, Rina Contoh</h1>', false);
        $user->profile->update(['full_name' => null]);
        $this->login('A', 'owner');
        $this->get('/')->assertSee('</span></h1>', false)->assertSee('Lengkapi nama Anda');
    }
}
