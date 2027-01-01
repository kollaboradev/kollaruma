<?php

use Laravel\Fortify\Features;

return [
    'guard' => 'web',
    'passwords' => 'users',
    'username' => 'email',
    'email' => 'email',
    'lowercase_usernames' => true,
    'home' => '/',
    'prefix' => '',
    'domain' => null,
    'middleware' => ['web', 'throttle:auth'],
    'limiters' => ['login' => 'login', 'two-factor' => 'two-factor'],
    'views' => true,
    'paths' => [
        'login' => '/masuk', 'logout' => '/keluar', 'register' => '/daftar',
        'password' => ['request' => '/lupa-sandi', 'email' => '/lupa-sandi', 'reset' => '/sandi-baru/{token}', 'update' => '/sandi-baru', 'confirm' => '/konfirmasi-sandi', 'confirmation' => '/konfirmasi-sandi/status'],
        'verification' => ['notice' => '/verifikasi-email', 'verify' => '/verifikasi-email/{id}/{hash}', 'send' => '/verifikasi-email/kirim'],
        'user-password' => ['update' => '/profil/sandi'],
        'two-factor' => ['login' => '/masuk/kode', 'enable' => '/profil/dua-langkah', 'confirm' => '/profil/dua-langkah/konfirmasi', 'disable' => '/profil/dua-langkah', 'qr-code' => '/profil/dua-langkah/qr', 'secret-key' => '/profil/dua-langkah/kunci', 'recovery-codes' => '/profil/dua-langkah/cadangan'],
    ],
    'features' => [
        Features::registration(),
        Features::resetPasswords(),
        Features::emailVerification(),
        Features::updatePasswords(),
        Features::twoFactorAuthentication(['confirm' => true, 'confirmPassword' => true]),
    ],
];
