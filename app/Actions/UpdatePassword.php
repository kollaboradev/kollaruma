<?php

namespace App\Actions;

use App\Models\User;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Validator;
use Illuminate\Support\Str;
use Illuminate\Validation\Rules\Password;
use Laravel\Fortify\Contracts\UpdatesUserPasswords;

class UpdatePassword implements UpdatesUserPasswords
{
    public function update(User $user, #[\SensitiveParameter] array $input): void
    {
        $data = Validator::make($input, [
            'current_password' => ['required', 'string', 'current_password:web'],
            'password' => ['required', 'string', 'confirmed', Password::defaults()],
        ], ['current_password.current_password' => 'Kata sandi sekarang tidak cocok.'], ['current_password' => 'kata sandi sekarang', 'password' => 'kata sandi baru'])->validateWithBag('updatePassword');
        // Token baru membuat "tetap masuk" di perangkat lain tidak berlaku lagi.
        $user->forceFill(['password' => $data['password'], 'remember_token' => Str::random(60)])->save();
        DB::table('sessions')->where('user_id', $user->id)->where('id', '!=', session()->getId())->delete();
    }
}
