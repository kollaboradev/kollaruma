<?php

namespace Database\Factories;

use App\Actions\CreateUser;
use App\Models\Invitation;
use App\Models\User;
use App\Services\Defaults;
use App\Support\Tenant;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;

/** Akun contoh lewat jalur yang sama dengan pendaftaran dan undangan, tanpa kunci admin database. */
class UserFactory
{
    /** Akun terverifikasi tanpa keluarga. */
    public static function account(?string $email = null, ?string $name = 'Pengguna Contoh', string $password = 'password', bool $verified = true, ?string $nickname = null): User
    {
        return CreateUser::make($email ?? Str::random(12).'@example.com', $password, $name, $nickname, $verified);
    }

    /** Pemilik dengan keluarga baru dan bagan akunnya. */
    public static function owner(string $household = 'Keluarga Contoh', string $relationship = 'husband', mixed ...$account): User
    {
        $user = self::account(...$account);
        Tenant::as($user->id, function () use ($household, $relationship) {
            DB::select('SELECT app.create_household(?, ?)', [$household, $relationship]);
            Tenant::forget();
            app(Defaults::class)->create(book());
        });

        return $user;
    }

    /** Undang dan terima. $role: manager, member, child, viewer, atau ID peran buatan sendiri. */
    public static function join(User $owner, string $role, string $relationship = 'other', mixed ...$account): User
    {
        $user = self::account(...$account);
        $token = Str::random(64);
        // Masa berlaku undangan diperiksa dengan jam database, jadi jam uji yang dibekukan dilepas sebentar.
        $clock = Carbon::getTestNow();
        Carbon::setTestNow();
        Tenant::as($owner->id, fn () => Invitation::make($user->email, book()->roles()->where(Str::isUuid($role) ? 'id' : 'key', $role)->firstOrFail(), $relationship, $token));
        Tenant::as($user->id, fn () => throw_unless(DB::selectOne('SELECT app.accept_invitation(?) AS s', [hash('sha256', $token)])->s === 'ok', 'Undangan contoh ditolak'));
        Carbon::setTestNow($clock);

        return $user;
    }
}
