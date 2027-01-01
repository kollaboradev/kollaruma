<?php

namespace App\Actions;

use App\Models\User;
use App\Support\Tenant;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Validator;
use Illuminate\Validation\Rules\Password;
use Laravel\Fortify\Contracts\ResetsUserPasswords;

/** Dipanggil setelah token dari email cocok. */
class ResetPassword implements ResetsUserPasswords
{
    public function reset(User $user, #[\SensitiveParameter] array $input): void
    {
        $data = Validator::make($input, ['password' => ['required', 'string', 'confirmed', Password::defaults()]], [], ['password' => 'kata sandi'])->validate();
        Tenant::act($user->id);
        $user->forceFill(['password' => $data['password']])->save();
        // Semua perangkat yang masih masuk harus masuk ulang.
        DB::table('sessions')->where('user_id', $user->id)->delete();
    }
}
