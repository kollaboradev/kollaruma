<?php

namespace Tests;

use Illuminate\Foundation\Testing\RefreshDatabase;

/** Tabel dibuat oleh kollaruma_owner, lalu semua uji berjalan sebagai kollaruma_app di dalam satu transaksi. */
trait FreshDatabase
{
    use RefreshDatabase;

    protected function migrateFreshUsing()
    {
        return ['--database' => 'owner', '--force' => true];
    }
}
