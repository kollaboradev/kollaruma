<?php

namespace Tests\Feature;

use App\Auth\UserProvider;
use App\Models\HouseholdMember;
use App\Models\Invitation;
use App\Notifications\Invited;
use App\Notifications\ResetPassword;
use App\Notifications\VerifyEmail;
use App\Support\Tenant;
use Database\Factories\UserFactory;
use Illuminate\Notifications\AnonymousNotifiable;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Notification;
use Illuminate\Support\Facades\URL;
use PragmaRX\Google2FA\Google2FA;
use Tests\FreshDatabase;
use Tests\TestCase;

/** Uji wajib 6, serta pendaftaran, verifikasi, kata sandi, dua langkah, dan penghapusan akun. */
class AccountTest extends TestCase
{
    use FreshDatabase;

    private function verify($user): void
    {
        $this->get(URL::temporarySignedRoute('verification.verify', now()->addHour(), ['id' => $user->id, 'hash' => sha1($user->email)]));
    }

    private function invite($owner, string $email, string $role = 'member'): string
    {
        $token = bin2hex(random_bytes(32));
        Tenant::as($owner->id, fn () => Invitation::make($email, book()->roles()->where('key', $role)->first(), 'other', $token));

        return $token;
    }

    public function test_register_verify_create_household_invite_and_join(): void
    {
        Notification::fake();
        $this->post('/daftar', ['name' => 'Rina Contoh', 'nickname' => 'Rina', 'email' => 'Rina@Example.com', 'password' => 'rahasia-123', 'password_confirmation' => 'rahasia-123'])->assertRedirect('/');
        $user = UserProvider::findByEmail('rina@example.com');
        Notification::assertSentTo($user, VerifyEmail::class);
        $this->assertTrue(str_starts_with($user->password, '$2y$') || str_starts_with($user->password, '$argon'));
        $this->get('/')->assertRedirect('/verifikasi-email');
        $this->get('/mulai')->assertRedirect('/verifikasi-email');
        $this->get('/verifikasi-email')->assertOk()->assertSee('rina@example.com');
        $this->verify($user);
        $this->get('/')->assertRedirect('/mulai');
        $this->get('/mulai')->assertOk();
        $this->post('/mulai', ['name' => 'Keluarga Rina', 'relationship' => 'wife'])->assertRedirect('/');
        $this->get('/')->assertOk()->assertSee(', Rina</h1>', false)->assertSee('Keluarga Rina, Pemilik');
        $this->post('/mulai', ['name' => 'Kedua', 'relationship' => 'wife'])->assertForbidden();

        // Undang anak: perlu persetujuan orang tua, lalu anak mendaftar dengan data minimal.
        $child = book()->roles()->where('key', 'child')->value('id');
        $data = ['email' => 'dito@example.com', 'relationship' => 'child', 'role_id' => $child];
        $this->post('/keluarga/undang', $data)->assertSessionHasErrorsIn('invite', 'consent');
        $this->post('/keluarga/undang', $data + ['consent' => 1])->assertSessionHasNoErrors();
        Notification::assertSentTo(new AnonymousNotifiable, Invited::class);
        $url = session('invite_url');
        $token = basename($url);
        $this->assertSame(0, DB::table('invitations')->where('token_hash', $token)->count());
        $this->assertSame(1, DB::table('invitations')->where('token_hash', hash('sha256', $token))->count());
        $this->post('/keluar');
        $this->flushSession();
        config(['finance.allow_registration' => false]);
        $this->get('/daftar')->assertNotFound();
        $this->get($url)->assertOk()->assertSee('Keluarga Rina')->assertSee('Anak')->assertDontSee('dito@example.com');
        $this->get('/daftar')->assertOk()->assertDontSee('Nama lengkap');
        $this->post('/daftar', ['name' => 'Nama Lengkap Anak', 'nickname' => 'Dito', 'email' => 'dito@example.com', 'password' => 'rahasia-123', 'password_confirmation' => 'rahasia-123'])->assertSessionHasNoErrors();
        $kid = UserProvider::findByEmail('dito@example.com');
        $this->post("/undangan/$token", ['aware' => 1])->assertRedirect('/verifikasi-email');
        $this->verify($kid);
        $this->get('/mulai')->assertRedirect("/undangan/$token");
        $this->post("/undangan/$token")->assertSessionHasErrors('aware');
        $this->post("/undangan/$token", ['aware' => 1])->assertRedirect('/');
        $this->get('/')->assertOk()->assertSee(', Dito</h1>', false)->assertSee('Orang tuamu bisa melihat')->assertDontSee('Nama Lengkap Anak');
        $this->assertNull($kid->profile()->value('full_name'));
        $this->assertTrue(HouseholdMember::where('user_id', $kid->id)->value('is_child'));
    }

    public function test_expired_used_revoked_and_mismatched_invitations_are_rejected(): void
    {
        $owner = UserFactory::owner();
        $user = UserFactory::account('tamu@example.com');
        $other = UserFactory::account('lain@example.com');
        $try = function (string $token, $as) {
            $this->actingAs($as);
            $r = $this->from("/undangan/$token")->post("/undangan/$token");

            return [$r, session('errors') ? json_encode(session('errors')) : null];
        };
        // Kedaluwarsa.
        $this->travel(-8)->days();
        $t = $this->invite($owner, 'tamu@example.com');
        $this->travelBack();
        $this->get("/undangan/$t")->assertOk()->assertSee('kedaluwarsa');
        $this->assertStringContainsString('kedaluwarsa', $try($t, $user)[1]);
        // Dibatalkan, dan undangan lama gugur saat diundang lagi.
        $old = $this->invite($owner, 'tamu@example.com');
        $new = $this->invite($owner, 'tamu@example.com');
        $this->flushSession();
        $this->assertStringContainsString('dibatalkan', $try($old, $user)[1]);
        // Email berbeda.
        $this->flushSession();
        $this->assertStringContainsString('email lain', $try($new, $other)[1]);
        // Email sama tetapi belum diverifikasi.
        $fresh = UserFactory::account('baru@example.com', verified: false);
        $t = $this->invite($owner, 'baru@example.com');
        Tenant::as($fresh->id, fn () => $this->assertSame('unverified', DB::selectOne('SELECT app.accept_invitation(?) AS s', [hash('sha256', $t)])->s));
        // Berhasil sekali, lalu tidak bisa dipakai lagi.
        $this->flushSession();
        $this->assertNull($try($new, $user)[1]);
        $this->get('/')->assertOk();
        $this->flushSession();
        $this->assertStringContainsString('sudah dipakai', $try($new, $user)[1]);
        $this->assertSame(1, HouseholdMember::where('user_id', $user->id)->count());
        // Yang sudah aktif di keluarga lain mendapat penjelasan, datanya tidak digabung.
        $second = UserFactory::owner('Keluarga Kedua');
        $t = $this->invite($second, 'tamu@example.com');
        $this->flushSession();
        $this->actingAs($user);
        $this->get("/undangan/$t")->assertOk()->assertSee('tidak digabung otomatis');
        $this->assertStringContainsString('keluarga lain', $try($t, $user)[1]);
        $this->get('/undangan/'.str_repeat('x', 64))->assertNotFound();
        // Undangan dari orang yang sudah dikeluarkan tidak berlaku.
        $manager = UserFactory::join($owner, 'manager');
        $t = $this->invite($manager, 'lain@example.com');
        Tenant::as($owner->id, fn () => HouseholdMember::where('user_id', $manager->id)->first()->forceFill(['status' => 'removed'])->save());
        $this->flushSession();
        $this->assertStringContainsString('dibatalkan', $try($t, $other)[1]);
    }

    public function test_password_reset_two_factor_and_sensitive_actions(): void
    {
        Notification::fake();
        $user = UserFactory::owner('Keluarga Contoh', 'husband', 'budi@example.com', 'Budi');
        // Jawaban untuk email yang tidak terdaftar sama dengan yang terdaftar.
        $a = $this->post('/lupa-sandi', ['email' => 'budi@example.com']);
        $b = $this->post('/lupa-sandi', ['email' => 'tidak-ada@example.com']);
        $this->assertSame([$a->status(), session('status')], [$b->status(), session('status')]);
        $b->assertSessionHasNoErrors();
        $token = null;
        Notification::assertSentTo($user, ResetPassword::class, function ($n) use (&$token) { $token = $n->token; return true; });
        $this->get("/sandi-baru/$token?email=budi@example.com")->assertOk();
        $this->post('/sandi-baru', ['token' => $token, 'email' => 'budi@example.com', 'password' => 'sandi-baru-1', 'password_confirmation' => 'sandi-baru-1'])->assertRedirect('/masuk');
        $this->post('/masuk', ['email' => 'budi@example.com', 'password' => 'password'])->assertSessionHasErrors('email');
        $this->post('/masuk', ['email' => 'budi@example.com', 'password' => 'sandi-baru-1'])->assertRedirect('/');
        // Tindakan penting meminta kata sandi lagi.
        foreach (['/profil/email', '/profil/ekspor', '/profil/hapus', '/keluarga/hapus'] as $url) {
            $this->get($url)->assertRedirect('/konfirmasi-sandi');
        }
        $this->post('/profil/dua-langkah')->assertRedirect('/konfirmasi-sandi');
        $this->get('/konfirmasi-sandi')->assertOk();
        $this->post('/konfirmasi-sandi', ['password' => 'salah'])->assertSessionHasErrors('password');
        $this->post('/konfirmasi-sandi', ['password' => 'sandi-baru-1'])->assertSessionHasNoErrors();
        foreach (['/profil/email', '/profil/ekspor', '/profil/hapus', '/keluarga/hapus'] as $url) {
            $this->get($url)->assertOk();
        }
        $this->post('/profil/dua-langkah')->assertSessionHasNoErrors();
        $this->get('/profil')->assertOk()->assertSee('Kunci:');
        $secret = decrypt(DB::table('users')->where('id', $user->id)->value('two_factor_secret'));
        $code = fn () => app(Google2FA::class)->getCurrentOtp($secret);
        $this->post('/profil/dua-langkah/konfirmasi', ['code' => '000000'])->assertSessionHasErrorsIn('confirmTwoFactorAuthentication', 'code');
        $this->post('/profil/dua-langkah/konfirmasi', ['code' => $code()])->assertSessionHasNoErrors();
        $this->get('/profil')->assertSee('kode cadangan');
        $backup = json_decode(decrypt(DB::table('users')->where('id', $user->id)->value('two_factor_recovery_codes')))[0];
        $this->post('/keluar');
        $this->post('/masuk', ['email' => 'budi@example.com', 'password' => 'sandi-baru-1'])->assertRedirect('/masuk/kode');
        $this->assertGuest();
        $this->get('/')->assertRedirect('/masuk');
        $this->post('/masuk/kode', ['code' => '000000'])->assertSessionHasErrors('code');
        $this->post('/masuk', ['email' => 'budi@example.com', 'password' => 'sandi-baru-1']);
        $this->get('/masuk/kode')->assertOk();
        $this->post('/masuk/kode', ['recovery_code' => $backup])->assertRedirect('/');
        $this->get('/')->assertOk()->assertSee(', Budi</h1>', false);
    }

    public function test_change_email_and_password_keep_the_account_safe(): void
    {
        Notification::fake();
        $user = UserFactory::owner('Keluarga Contoh', 'husband', 'budi@example.com', 'Budi');
        UserFactory::account('dipakai@example.com');
        $this->post('/masuk', ['email' => 'budi@example.com', 'password' => 'password']);
        $this->put('/profil/sandi', ['current_password' => 'salah', 'password' => 'sandi-baru-1', 'password_confirmation' => 'sandi-baru-1'])->assertSessionHasErrorsIn('updatePassword', 'current_password');
        $this->put('/profil/sandi', ['current_password' => 'password', 'password' => 'sandi-baru-1', 'password_confirmation' => 'sandi-baru-1'])->assertSessionHasNoErrors();
        $this->get('/')->assertOk();
        $this->post('/konfirmasi-sandi', ['password' => 'sandi-baru-1']);
        $this->put('/profil/email', ['email' => 'dipakai@example.com'])->assertSessionHasErrors('email');
        $this->put('/profil/email', ['email' => 'budi.baru@example.com'])->assertRedirect('/verifikasi-email');
        $this->get('/')->assertRedirect('/verifikasi-email');
        $this->assertNull(UserProvider::findByEmail('budi@example.com'));
        Tenant::act($user->id);
        $this->verify($user->fresh());
        $this->get('/')->assertOk();
    }

    public function test_deleting_an_account_keeps_shared_records_and_removes_private_ones(): void
    {
        $owner = UserFactory::owner();
        $member = UserFactory::join($owner, 'member', 'other', 'anggota@example.com');
        [$shared, $cat] = Tenant::as($owner->id, fn () => [book()->accounts()->create(['name' => 'Bersama', 'type' => 'bank', 'opening_balance' => 1000])->id, book()->categories()->where('code', '5-1000')->value('id')]);
        $this->actingAs($member);
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 5, 'date' => today()->toDateString(), 'account_id' => $shared, 'category_id' => $cat, 'description' => 'Bersama'])->assertSessionHasNoErrors();
        $this->post('/pembukuan', ['book' => $member->id])->assertRedirect('/');
        $this->post('/rekening', ['name' => 'Milikku', 'type' => 'bank', 'opening_balance' => 900])->assertSessionHasNoErrors();
        $mine = DB::table('accounts')->where('name', 'Milikku')->first();
        $this->assertSame($member->id, $mine->private_to);
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 5, 'date' => today()->toDateString(), 'account_id' => $mine->id, 'category_id' => $cat, 'description' => 'Pribadi'])->assertSessionHasNoErrors();
        $this->session(['auth.password_confirmed_at' => time()]);
        $this->delete('/profil/hapus', ['confirm' => 'hapus'])->assertSessionHasErrors('confirm');
        $this->delete('/profil/hapus', ['confirm' => 'HAPUS'])->assertRedirect('/masuk');
        $this->assertGuest();
        $this->assertNull(UserProvider::findByEmail('anggota@example.com'));
        Tenant::act($owner->id);
        $this->assertSame([['Bersama', null]], DB::table('transactions')->get()->map(fn ($t) => [$t->description, $t->created_by])->all());
        // Pemilik yang sendirian boleh menghapus akunnya, dan keluarganya ikut terhapus.
        $this->actingAs($owner);
        $this->session(['auth.password_confirmed_at' => time()]);
        $this->delete('/profil/hapus', ['confirm' => 'HAPUS'])->assertRedirect('/masuk');
        $this->assertNull(UserProvider::findByEmail($owner->email));
    }

    public function test_device_list_and_household_closing(): void
    {
        config(['session.driver' => 'database']);
        Notification::fake();
        $owner = UserFactory::owner();
        $other = UserFactory::account();
        DB::table('sessions')->insert([['id' => 'lama', 'user_id' => $owner->id, 'ip_address' => '10.0.0.1', 'user_agent' => 'Mozilla iPhone Safari', 'payload' => '', 'last_activity' => time()], ['id' => 'lain', 'user_id' => $other->id, 'ip_address' => '10.9.9.9', 'user_agent' => 'Mozilla Android Chrome', 'payload' => '', 'last_activity' => time()]]);
        $this->actingAs($owner);
        $this->get('/profil')->assertOk()->assertSee('Safari di iPhone')->assertDontSee('10.9.9.9');
        $this->delete('/profil/perangkat/'.hash('sha256', 'lain'))->assertNotFound();
        $this->delete('/profil/perangkat/'.hash('sha256', 'lama'))->assertSessionHasNoErrors();
        $this->assertSame(['lain'], DB::table('sessions')->whereIn('id', ['lama', 'lain'])->pluck('id')->all());
        $this->session(['auth.password_confirmed_at' => time()]);
        $this->delete('/keluarga', ['confirm' => 'salah'])->assertSessionHasErrors('confirm');
        $this->delete('/keluarga', ['confirm' => 'Keluarga Contoh'])->assertRedirect('/keluarga');
        $this->get('/')->assertOk()->assertSee('akan dihapus pada');
        $this->post('/keluarga/batal-hapus');
        $this->get('/')->assertDontSee('akan dihapus pada');
        $this->get('/aktivitas')->assertOk()->assertSee('meminta penghapusan');
    }
}
