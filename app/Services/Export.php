<?php

namespace App\Services;

use App\Support\Tenant;
use App\Support\Xlsx;
use Illuminate\Support\Facades\DB;

/**
 * Ekspor data ke ZIP berisi CSV (untuk Excel) dan JSON. Baris yang keluar dibatasi dua kali: oleh pilihan di sini
 * dan oleh Row Level Security. Data pribadi tetap terbaca pemiliknya setelah ia keluar dari keluarga.
 */
class Export
{
    /** Tabel yang punya kolom private_to => nama berkas. */
    private const BOOKS = [
        'accounts' => 'rekening', 'transactions' => 'transaksi', 'recurring_transactions' => 'transaksi-rutin', 'budgets' => 'anggaran', 'assets' => 'aset', 'investments' => 'investasi',
        'debts' => 'utang-piutang', 'goals' => 'target', 'ledger_accounts' => 'akun', 'net_worth_snapshots' => 'kekayaan-bersih', 'financial_profiles' => 'data-analisa',
    ];

    /** Rincian => [induk, kolom, nama berkas]. */
    private const DETAILS = [
        'asset_valuations' => ['assets', 'asset_id', 'nilai-aset'], 'asset_depreciations' => ['assets', 'asset_id', 'penyusutan-aset'], 'investment_trades' => ['investments', 'investment_id', 'transaksi-investasi'],
        'debt_payments' => ['debts', 'debt_id', 'pembayaran-utang'], 'goal_entries' => ['goals', 'goal_id', 'setoran-target'], 'credit_payments' => ['accounts', 'account_id', 'pembayaran-kartu'],
    ];

    private const SHARED = ['categories' => 'kategori', 'beneficiaries' => 'peruntukan', 'family_members' => 'data-diri'];

    /** Tulis ZIP ke berkas sementara yang hanya terbaca proses ini, lalu kembalikan alamatnya. */
    public function build(bool $shared): string
    {
        $files = $json = [];
        $add = function (string $name, $rows) use (&$files, &$json) {
            $rows = collect($rows)->map(fn ($r) => (array) $r)->all();
            $json[$name] = $rows;
            if ($rows) {
                $files["$name.csv"] = $this->csv($rows);
            }
        };
        $in = fn (string $table, string $as = '') => $shared
            ? DB::table($table)->where('household_id', Tenant::householdId())->whereNull('private_to')
            : DB::table($table)->where('private_to', Tenant::userId());
        if ($shared) {
            $add('keluarga', DB::table('households')->where('id', Tenant::householdId())->get(['id', 'name', 'address', 'city', 'phone', 'opening_date', 'created_at']));
            foreach (self::SHARED as $table => $name) {
                $add($name, DB::table($table)->where('household_id', Tenant::householdId())->orderBy('id')->get());
            }
        } else {
            $add('profil', DB::table('profiles')->where('id', Tenant::userId())->get());
            $add('akun-login', DB::table('users')->where('id', Tenant::userId())->get(['id', 'email', 'email_verified_at', 'created_at']));
            // Nama kategori ikut supaya transaksi tetap terbaca setelah keluar dari keluarga.
            $names = DB::table('categories')->pluck('name', 'id');
        }
        foreach (self::BOOKS as $table => $name) {
            $rows = $in($table)->orderBy('id')->get();
            if (! $shared && $table === 'transactions') {
                $rows->each(fn ($r) => $r->category_name = $names[$r->category_id] ?? null);
            }
            $add($name, $rows);
        }
        foreach (self::DETAILS as $table => [$parent, $column, $name]) {
            $add($name, DB::table($table)->whereIn($column, $in($parent)->select('id'))->orderBy('id')->get());
        }
        $files['data.json'] = json_encode($json, JSON_PRETTY_PRINT | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
        $path = tempnam(sys_get_temp_dir(), 'ekspor');
        chmod($path, 0600);
        file_put_contents($path, Xlsx::zip($files));

        return $path;
    }

    private function csv(array $rows): string
    {
        $out = fopen('php://temp', 'r+');
        fwrite($out, "\xEF\xBB\xBF");
        fputcsv($out, array_keys($rows[0]), ';', '"', '');
        foreach ($rows as $r) {
            // Awali tanda kutip supaya isian yang diawali =, +, - atau @ tidak dijalankan sebagai rumus.
            fputcsv($out, array_map(fn ($v) => is_string($v) && ! is_numeric($v) && preg_match('/^[=+\-@\t\r]/', $v) ? "'$v" : (is_bool($v) ? (int) $v : $v), array_values($r)), ';', '"', '');
        }
        rewind($out);

        return stream_get_contents($out);
    }
}
