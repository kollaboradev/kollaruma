<?php

use App\Actions\CreateUser;
use App\Auth\UserProvider;
use App\Models\Household;
use App\Services\Defaults;
use App\Services\Depreciation;
use App\Services\NetWorth;
use App\Services\PriceFeed;
use App\Services\Recurring;
use App\Support\Tenant;
use Illuminate\Support\Facades\Artisan;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Facades\Schedule;
use Illuminate\Support\Facades\Validator;

// Proses harian memakai akun database kollaruma_worker: satu keluarga setiap kali, dan satu keluarga yang gagal tidak menghentikan yang lain.
$each = function (Closure $run): int {
    $failed = 0;
    foreach (DB::connection('worker')->table('households')->orderBy('id')->pluck('id') as $id) {
        try {
            Tenant::work($id, $run);
        } catch (Throwable $e) {
            $failed++;
            Log::error('Proses harian gagal', ['keluarga' => $id, 'jenis' => $e::class, 'kode' => $e->getCode()]);
        }
    }

    return $failed;
};

Artisan::command('finance:daily', function (Recurring $recurring, Depreciation $depreciation, NetWorth $netWorth) use ($each) {
    $done = $assets = 0;
    $failed = $each(function (Household $home) use ($recurring, $depreciation, $netWorth, &$done, &$assets) {
        $done += $recurring->run($home);
        $assets += $depreciation->syncAll($home);
        $netWorth->snapshot($home);
    });
    $purged = DB::connection('worker')->selectOne('SELECT app.purge_households() AS n')->n;
    $this->info("Transaksi rutin dicatat: $done. Aset diperiksa: $assets. Keluarga dihapus setelah masa tenggang: $purged.");
    $failed && $this->error("Gagal untuk $failed keluarga, lihat log.");

    return $failed ? 1 : 0;
})->purpose('Catat transaksi rutin, penyusutan aset, kekayaan bersih, dan hapus keluarga yang masa tenggangnya habis');

Artisan::command('finance:admin', function (Defaults $defaults) {
    $admin = config('finance.admin');
    if (! $admin['email'] || ! $admin['password']) {
        $this->warn('ADMIN_EMAIL atau ADMIN_PASSWORD kosong, akun awal tidak dibuat. Pengguna bisa mendaftar dari aplikasi.');

        return 0;
    }
    // Akun yang sudah ada tidak diubah, supaya kata sandi yang diganti dari aplikasi tidak tertimpa.
    if (UserProvider::findByEmail($admin['email'])) {
        return 0;
    }
    $check = Validator::make($admin, ['email' => 'email', 'password' => 'min:8']);
    if ($check->fails()) {
        $this->error(implode(' ', $check->errors()->all()));

        return 1;
    }
    $user = CreateUser::make($admin['email'], $admin['password'], $admin['name'] ?: null, verified: true);
    Tenant::as($user->id, function () use ($defaults) {
        DB::select('SELECT app.create_household(?, ?)', ['Keluarga', 'other']);
        Tenant::forget();
        $defaults->create(book());
    });
    $this->info('Akun awal dibuat: '.$admin['email']);

    return 0;
})->purpose('Buat akun pertama dari ADMIN_EMAIL dan ADMIN_PASSWORD. Akun ini pelanggan biasa, bukan admin semua keluarga');

Artisan::command('finance:prices', function (PriceFeed $feed) use ($each) {
    // Harga diambil sekali untuk semua keluarga. Yang dikirim ke luar hanya kode saham dan kripto.
    $stocks = $crypto = [];
    $each(function () use ($feed, &$stocks, &$crypto) {
        $stocks = array_merge($stocks, $feed->codes('stock'));
        $crypto = array_merge($crypto, $feed->codes('crypto'));
    });
    $failed = $feed->fetch(array_unique($stocks), array_unique($crypto));
    $updated = 0;
    $each(function () use ($feed, &$updated) {
        $updated += $feed->applyAll();
    });
    $this->info("Harga investasi diperbarui: $updated");
    $failed && $this->warn('Gagal diambil: '.implode(', ', $failed));
})->purpose('Ambil harga emas, saham, dan kripto terbaru');

foreach (array_filter(array_map('trim', explode(',', config('finance.prices.times')))) as $time) {
    Schedule::command('finance:prices')->dailyAt($time)->withoutOverlapping();
}
Schedule::command('finance:daily')->dailyAt(config('finance.schedule_time'))->withoutOverlapping();
