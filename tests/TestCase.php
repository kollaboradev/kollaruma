<?php

namespace Tests;

use App\Support\Tenant;
use Illuminate\Foundation\Testing\TestCase as BaseTestCase;

/** Semua uji berjalan sebagai kollaruma_app, akun database yang dipakai aplikasi. Akun kollaruma_owner hanya untuk migrasi. */
abstract class TestCase extends BaseTestCase
{
    /** Setiap permintaan menutup identitasnya sendiri. Kembalikan supaya uji bisa memeriksa data pengguna yang sama. */
    public function call($method, $uri, $parameters = [], $cookies = [], $files = [], $server = [], $content = null)
    {
        $response = parent::call($method, $uri, $parameters, $cookies, $files, $server, $content);
        Tenant::act(auth()->hasUser() ? auth()->id() : null);

        return $response;
    }
}
