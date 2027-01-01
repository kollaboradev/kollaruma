<?php

namespace App\Actions;

use App\Auth\UserProvider;
use App\Models\Profile;
use App\Models\User;
use App\Support\Tenant;
use Closure;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Validator;
use Illuminate\Validation\Rules\Password;
use Laravel\Fortify\Contracts\CreatesNewUsers;

/** Pendaftaran: akun dan nama saja. Keluarga dibuat atau diikuti setelah email diverifikasi. */
class CreateUser implements CreatesNewUsers
{
    public static function freeEmail(?User $except = null): Closure
    {
        return function (string $attribute, mixed $value, Closure $fail) use ($except) {
            $found = is_string($value) ? UserProvider::findByEmail($value) : null;
            if ($found && ! $found->is($except)) {
                $fail('Email ini sudah dipakai.');
            }
        };
    }

    public function create(array $input): User
    {
        abort_unless(config('finance.allow_registration') || session('invitation'), 404);
        $child = (bool) session('invitation_child');
        $data = Validator::make($input, [
            // Akun anak hanya menyimpan nama panggilan dan email.
            'name' => [$child ? 'exclude' : 'required', 'string', 'max:120'],
            'nickname' => [$child ? 'required' : 'nullable', 'string', 'max:40'],
            'email' => ['required', 'string', 'email', 'max:190', self::freeEmail()],
            'password' => ['required', 'string', 'confirmed', Password::defaults()],
        ], [], ['name' => 'nama', 'nickname' => 'nama panggilan', 'password' => 'kata sandi'])->validate();

        return self::make($data['email'], $data['password'], $data['name'] ?? null, $data['nickname'] ?? null);
    }

    public static function make(string $email, #[\SensitiveParameter] string $password, ?string $name, ?string $nickname = null, bool $verified = false): User
    {
        return DB::transaction(function () use ($email, $password, $name, $nickname, $verified) {
            $user = new User(['email' => $email, 'password' => $password]);
            $user->forceFill(['email_verified_at' => $verified ? now() : null])->save();
            Tenant::as($user->id, fn () => (new Profile)->forceFill(['id' => $user->id, 'full_name' => $name, 'nickname' => $nickname])->save());

            return $user;
        });
    }
}
