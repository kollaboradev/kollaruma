<?php

namespace App\Services\Accounting;

use App\Models\Account;
use App\Models\LedgerAccount;
use App\Models\Household;

/**
 * Bagan akun lengkap. Akun 1, 2, 3 dan beberapa akun 4/5 ditetapkan di sini;
 * rekening pengguna menjadi rincian kas/bank, dan kategori menjadi akun pendapatan/beban.
 */
class Coa
{
    public const TYPES = ['asset' => 'Aset', 'liability' => 'Liabilitas', 'equity' => 'Ekuitas', 'income' => 'Pendapatan', 'expense' => 'Beban', 'oci' => 'Penghasilan komprehensif lain'];

    public const ACCOUNT_GROUP = ['cash' => '1-1000', 'bank' => '1-1100', 'ewallet' => '1-1200', 'savings' => '1-1300', 'credit' => '2-1000'];

    public const ASSET = ['property' => '1-3000', 'vehicle' => '1-3100', 'equipment' => '1-3200', 'electronics' => '1-3300', 'personal' => '1-3400', 'other' => '1-3500'];

    public const DEPRECIATION = ['property' => '1-3900', 'vehicle' => '1-3910', 'equipment' => '1-3920', 'electronics' => '1-3930', 'personal' => '1-3940', 'other' => '1-3950'];

    public const INVESTMENT = ['deposit' => '1-2000', 'gold' => '1-2100', 'mutual_fund' => '1-2200', 'stock' => '1-2300', 'bond' => '1-2400', 'crypto' => '1-2500', 'p2p' => '1-2600', 'business' => '1-2700'];

    public const DEBT = ['credit_card' => '2-1100', 'paylater' => '2-1200', 'personal' => '2-1300', 'other' => '2-1400', 'vehicle' => '2-2000', 'mortgage' => '2-2100', 'unsecured' => '2-1500', 'online_loan' => '2-1510', 'business' => '2-2200'];

    public const RECEIVABLE = '1-1500';

    public const CAPITAL = '3-1000';

    public const RETAINED = '3-2000';

    public const REVALUATION = '3-3000';

    public const UNREALIZED = '3-3100';

    /** Penyeimbang pemindahan antara rekening bersama dan rekening pribadi. */
    public const PRIVATE = '3-4000';

    public const ASSET_GAIN = '4-9000';

    public const INVESTMENT_GAIN = '4-9100';

    public const DEPRECIATION_EXPENSE = '5-9000';

    public const ASSET_LOSS = '5-9100';

    public const INVESTMENT_LOSS = '5-9200';

    /** kode => [nama, jenis, bagian laporan] */
    private const FIXED = [
        '1-1000' => ['Kas', 'asset', 'Aset lancar'], '1-1100' => ['Bank', 'asset', 'Aset lancar'], '1-1200' => ['E-wallet', 'asset', 'Aset lancar'],
        '1-1300' => ['Tabungan', 'asset', 'Aset lancar'], '1-1500' => ['Piutang', 'asset', 'Aset lancar'],
        '1-2000' => ['Deposito', 'asset', 'Investasi'], '1-2100' => ['Emas', 'asset', 'Investasi'], '1-2200' => ['Reksa dana', 'asset', 'Investasi'],
        '1-2300' => ['Saham', 'asset', 'Investasi'], '1-2400' => ['Obligasi', 'asset', 'Investasi'], '1-2500' => ['Kripto', 'asset', 'Investasi'],
        '1-2600' => ['P2P lending', 'asset', 'Investasi'], '1-2700' => ['Penyertaan usaha', 'asset', 'Investasi'],
        '1-3000' => ['Tanah & bangunan', 'asset', 'Aset tetap'], '1-3100' => ['Kendaraan', 'asset', 'Aset tetap'], '1-3200' => ['Peralatan', 'asset', 'Aset tetap'],
        '1-3300' => ['Elektronik', 'asset', 'Aset tetap'], '1-3400' => ['Barang pribadi', 'asset', 'Aset tetap'], '1-3500' => ['Aset lainnya', 'asset', 'Aset tetap'],
        '1-3900' => ['Akumulasi penyusutan bangunan', 'asset', 'Aset tetap'], '1-3910' => ['Akumulasi penyusutan kendaraan', 'asset', 'Aset tetap'],
        '1-3920' => ['Akumulasi penyusutan peralatan', 'asset', 'Aset tetap'], '1-3930' => ['Akumulasi penyusutan elektronik', 'asset', 'Aset tetap'],
        '1-3940' => ['Akumulasi penyusutan barang pribadi', 'asset', 'Aset tetap'], '1-3950' => ['Akumulasi penyusutan aset lainnya', 'asset', 'Aset tetap'],
        '2-1000' => ['Rekening kartu kredit & paylater', 'liability', 'Liabilitas jangka pendek'], '2-1100' => ['Utang kartu kredit', 'liability', 'Liabilitas jangka pendek'],
        '2-1200' => ['Utang paylater', 'liability', 'Liabilitas jangka pendek'], '2-1300' => ['Pinjaman pribadi', 'liability', 'Liabilitas jangka pendek'],
        '2-1400' => ['Utang lainnya', 'liability', 'Liabilitas jangka pendek'], '2-2000' => ['Kredit kendaraan', 'liability', 'Liabilitas jangka panjang'],
        '2-1500' => ['KTA & pinjaman tunai', 'liability', 'Liabilitas jangka pendek'], '2-1510' => ['Pinjaman online', 'liability', 'Liabilitas jangka pendek'],
        '2-2100' => ['KPR / KPA', 'liability', 'Liabilitas jangka panjang'], '2-2200' => ['Kredit usaha', 'liability', 'Liabilitas jangka panjang'],
        '3-1000' => ['Modal awal', 'equity', 'Ekuitas'], '3-2000' => ['Saldo surplus', 'equity', 'Ekuitas'],
        '3-3000' => ['Surplus revaluasi aset', 'oci', 'Ekuitas'], '3-3100' => ['Untung/rugi investasi belum terealisasi', 'oci', 'Ekuitas'],
        '3-4000' => ['Dana rekening pribadi', 'equity', 'Ekuitas'],
        '4-9000' => ['Untung penjualan aset', 'income', 'Pendapatan lain-lain'], '4-9100' => ['Untung penjualan investasi', 'income', 'Pendapatan lain-lain'],
        '5-9000' => ['Beban penyusutan', 'expense', 'Beban lain-lain'], '5-9100' => ['Rugi penjualan aset', 'expense', 'Beban lain-lain'], '5-9200' => ['Rugi penjualan investasi', 'expense', 'Beban lain-lain'],
    ];

    /** Letak akun buatan sendiri: bagian laporan => [jenis, kode pertama]. */
    public const SECTION_START = [
        'Aset lancar' => ['asset', 1600], 'Investasi' => ['asset', 2800], 'Aset tetap' => ['asset', 3600],
        'Liabilitas jangka pendek' => ['liability', 1600], 'Liabilitas jangka panjang' => ['liability', 2300], 'Ekuitas' => ['equity', 1100],
    ];

    private const DIGIT = ['asset' => '1', 'liability' => '2', 'equity' => '3', 'income' => '4', 'expense' => '5'];

    public static function fixedName(string $code): ?string
    {
        return self::FIXED[$code][0] ?? null;
    }

    /** @var array<string, object{code:string, name:string, type:string, section:string, parent:?string, debit:bool}> */
    public array $accounts = [];

    /** @var array<int, string> id rekening => kode */
    public array $byAccount = [];

    /** @var array<int, string> id kategori => kode */
    public array $byCategory = [];

    public function __construct(Household $home)
    {
        $own = LedgerAccount::where('household_id', $home->id)->get();
        $system = $own->where('is_system', true)->keyBy('code');
        foreach (self::FIXED as $code => [$name, $type, $section]) {
            $this->add($code, $system[$code]->name ?? $name, $type, $section);
            $this->accounts[$code]->hidden = $system[$code]->is_hidden ?? false;
        }
        foreach ($own->where('is_system', false) as $a) {
            $this->add($a->code, $a->name, $a->type, $a->section, $a->parent_code);
            $this->accounts[$a->code]->ledger = $a->id;
        }
        $next = [];
        foreach (Account::where('household_id', $home->id)->orderBy('id')->get() as $a) {
            $group = self::ACCOUNT_GROUP[$a->type];
            $next[$group] = ($next[$group] ?? 0) + 1;
            $code = substr($group, 0, 2).((int) substr($group, 2) + $next[$group]);
            $this->add($code, $a->name, $this->accounts[$group]->type, $this->accounts[$group]->section, $group);
            $this->accounts[$code]->account = $a->id;
            $this->byAccount[$a->id] = $code;
        }
        $categories = $home->categories()->get()->keyBy('id');
        foreach ($categories as $c) {
            $parent = $c->parent_id ? $categories[$c->parent_id]->code : null;
            $this->add($c->code, $c->name, $c->type, $c->type === 'income' ? 'Pendapatan' : 'Beban', $parent);
            $this->accounts[$c->code]->category = $c->id;
            $this->byCategory[$c->id] = $c->code;
        }
        ksort($this->accounts);
    }

    private function add(string $code, string $name, string $type, string $section, ?string $parent = null): void
    {
        $this->accounts[$code] = (object) ['code' => $code, 'name' => $name, 'type' => $type, 'section' => $section, 'parent' => $parent, 'debit' => in_array($type, ['asset', 'expense'])];
    }

    public function isCash(string $code): bool
    {
        return $code >= '1-1000' && $code < '1-1400';
    }

    /** Kode bawaan untuk transaksi tanpa kategori; dibuat lagi bila pengguna sudah mengganti kodenya. */
    public function fallback(string $type): string
    {
        [$code, $name] = $type === 'income' ? ['4-1600', 'Pemasukan lain'] : ['5-3900', 'Lainnya'];
        if (! isset($this->accounts[$code])) {
            $this->add($code, $name, $type, $type === 'income' ? 'Pendapatan' : 'Beban');
        }

        return $code;
    }

    /** Akun yang diisi aplikasi sendiri tidak bisa diberi rincian buatan. */
    public function canHaveChild(string $code): bool
    {
        return ! $this->reserved($code) && ! in_array($code, [self::RETAINED, self::REVALUATION, self::UNREALIZED]);
    }

    /** Rentang kode rekening (kas, bank, e-wallet, tabungan, kartu kredit) dan akumulasi penyusutan. */
    private function reserved(string $code): bool
    {
        return $this->isCash($code) || str_starts_with($code, '2-10') || str_starts_with($code, '1-39');
    }

    public function nextCode(string $section, ?string $parent = null): string
    {
        [$type, $n] = self::SECTION_START[$section];
        $n = $parent ? (int) substr($parent, 2) + 1 : $n;
        while (isset($this->accounts[self::DIGIT[$type].'-'.$n])) {
            $n += $parent ? 1 : 10;
        }

        return self::DIGIT[$type].'-'.$n;
    }

    /** Alasan sebuah kode baru tidak bisa dipakai, atau null bila boleh. */
    public function codeError(string $code, string $type): ?string
    {
        return match (true) {
            ! preg_match('/^'.self::DIGIT[$type].'-\d{4}$/', $code) => 'Kode harus berbentuk '.self::DIGIT[$type].'-0000, yaitu angka '.self::DIGIT[$type].', tanda hubung, lalu empat angka.',
            isset($this->accounts[$code]) => "Kode $code sudah dipakai {$this->accounts[$code]->name}.",
            $this->reserved($code) => 'Kode ini disediakan untuk rekening atau akumulasi penyusutan. Pakai kode lain.',
            default => null,
        };
    }

    /** Akun kelompok beserta rinciannya. */
    public function family(string $code): array
    {
        return array_values(array_filter(array_keys($this->accounts), fn ($c) => $c === $code || $this->accounts[$c]->parent === $code));
    }
}
