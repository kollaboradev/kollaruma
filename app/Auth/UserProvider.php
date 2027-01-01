<?php

namespace App\Auth;

use App\Models\User;
use App\Support\Tenant;
use Illuminate\Auth\EloquentUserProvider;
use Illuminate\Contracts\Auth\Authenticatable;

/**
 * Tabel users tertutup oleh Row Level Security: tanpa pengguna yang login, tidak ada baris yang terbaca.
 * Pencarian lewat email hanya melalui fungsi database app.find_user, dan setelah sesi dikenali
 * ID-nya diberitahukan ke database lewat Tenant::act.
 */
class UserProvider extends EloquentUserProvider
{
    public function retrieveById($identifier)
    {
        return $this->known($identifier, fn () => parent::retrieveById($identifier));
    }

    public function retrieveByToken($identifier, #[\SensitiveParameter] $token)
    {
        return $this->known($identifier, fn () => parent::retrieveByToken($identifier, $token));
    }

    private function known(mixed $id, \Closure $find): ?Authenticatable
    {
        Tenant::act((string) $id);
        $user = $find();
        if (! $user) {
            Tenant::act(null);
        }

        return $user;
    }

    public function retrieveByCredentials(#[\SensitiveParameter] array $credentials)
    {
        return empty($credentials['email']) ? null : self::findByEmail($credentials['email']);
    }

    public static function findByEmail(string $email): ?User
    {
        return User::fromQuery('SELECT * FROM app.find_user(?)', [mb_strtolower(trim($email))])->first();
    }

    public function updateRememberToken(Authenticatable $user, #[\SensitiveParameter] $token)
    {
        Tenant::as($user->getAuthIdentifier(), fn () => parent::updateRememberToken($user, $token));
    }

    public function rehashPasswordIfRequired(Authenticatable $user, #[\SensitiveParameter] array $credentials, bool $force = false)
    {
        Tenant::as($user->getAuthIdentifier(), fn () => parent::rehashPasswordIfRequired($user, $credentials, $force));
    }
}
