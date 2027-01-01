<?php

use App\Models\Household;
use App\Services\Ledger;
use App\Support\Tenant;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Support\Carbon;

if (! function_exists('book')) {
    /** Keluarga pengguna yang masuk, pada pembukuan yang sedang dibuka. */
    function book(): Household
    {
        return Tenant::member()->household;
    }
}

if (! function_exists('may')) {
    /** Untuk menampilkan tombol. Pemeriksaan sebenarnya tetap di server dan database. */
    function may(string $permission, ?Model $item = null): bool
    {
        return Tenant::may($permission, $item);
    }
}

if (! function_exists('spend_spec')) {
    /** Aturan untuk formulir yang mengurangi saldo: hasil kali tiap kelompok isian dijumlahkan. */
    function spend_spec(array $sum, array $when = []): string
    {
        $balances = app(Ledger::class)->accounts(book())->mapWithKeys(fn ($a) => [$a->id => [$a->balance, $a->type === 'credit']]);

        return json_encode(['symbol' => config('finance.symbol'), 'balances' => (object) $balances->all(), 'sum' => $sum, 'when' => (object) $when]);
    }
}

if (! function_exists('money')) {
    function money(float|string|null $value, ?int $decimals = null): string
    {
        $value = (float) $value;
        $decimals ??= config('finance.decimals');

        return ($value < 0 ? '-' : '').config('finance.symbol').number_format(abs($value), $decimals, ',', '.');
    }
}

if (! function_exists('money_short')) {
    /** Rupiah ringkas untuk label grafik, misalnya Rp8,4 jt. */
    function money_short(float|string|null $value): string
    {
        $a = abs((float) $value);
        [$n, $unit] = match (true) {
            $a >= 1e12 => [$a / 1e12, ' T'],
            $a >= 1e9 => [$a / 1e9, ' M'],
            $a >= 1e6 => [$a / 1e6, ' jt'],
            $a >= 1e3 => [$a / 1e3, ' rb'],
            default => [$a, ''],
        };

        return ((float) $value < 0 ? '-' : '').config('finance.symbol').qty($n, $n >= 100 ? 0 : 1).$unit;
    }
}

if (! function_exists('qty')) {
    /** Angka tanpa nol di belakang koma. */
    function qty(float|string|null $value, int $max = 8): string
    {
        $s = number_format((float) $value, $max, ',', '.');

        return str_contains($s, ',') ? rtrim(rtrim($s, '0'), ',') : $s;
    }
}

if (! function_exists('month_range')) {
    /** @return array{0:string,1:string} Tanggal pertama dan terakhir dari "YYYY-MM". */
    function month_range(string $month): array
    {
        $start = Carbon::createFromFormat('!Y-m', $month);

        return [$start->toDateString(), $start->copy()->endOfMonth()->toDateString()];
    }
}
