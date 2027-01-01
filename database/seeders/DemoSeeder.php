<?php

namespace Database\Seeders;

use App\Models\MarketPrice;
use App\Services\CreditBills;
use App\Services\Debts;
use App\Services\Depreciation;
use App\Services\Investments;
use App\Services\Ledger;
use App\Services\NetWorth;
use App\Services\PriceFeed;
use App\Services\Recurring;
use App\Support\Tenant;
use Database\Factories\UserFactory;
use Illuminate\Database\Seeder;
use Illuminate\Support\Carbon;

/** Data contoh fiktif selama 12 bulan. Jangan dijalankan di server yang dipakai sungguhan. */
class DemoSeeder extends Seeder
{
    public function run(Ledger $ledger, Investments $investments, Debts $debts, Depreciation $depreciation, NetWorth $netWorth, Recurring $recurring, PriceFeed $feed, CreditBills $bills): void
    {
        mt_srand(7);
        $real = Carbon::now();
        // Empat akun dengan peran berbeda. Kata sandi semuanya: demo-keuangan
        $user = UserFactory::owner('Keluarga Contoh', 'husband', 'demo@example.com', 'Bima Contoh', 'demo-keuangan', true, 'Bima');
        $wife = UserFactory::join($user, 'manager', 'wife', 'istri@example.com', 'Rina Contoh', 'demo-keuangan', true, 'Rina');
        $child = UserFactory::join($user, 'child', 'child', 'anak@example.com', null, 'demo-keuangan', true, 'Dito');
        UserFactory::join($user, 'viewer', 'other', 'kakek@example.com', 'Kakek Contoh', 'demo-keuangan');
        Tenant::act($user->id);
        $home = book();
        $home->update(['address' => 'Jalan Contoh No. 1', 'city' => 'Kota Contoh']);
        $start = $real->copy()->startOfMonth()->subMonths(11);
        Carbon::setTestNow($start);

        $acc = ['cash' => $home->accounts()->first()];
        $acc['cash']->update(['opening_balance' => 750000]);
        foreach ([['bank', 'BCA utama', 'bank', 18500000], ['joint', 'Mandiri belanja', 'bank', 4200000], ['wallet', 'GoPay', 'ewallet', 350000], ['save', 'Tabungan BSI', 'savings', 32000000], ['card', 'Kartu kredit BNI', 'credit', -1250000], ['later', 'SPayLater', 'credit', 0]] as [$k, $name, $type, $opening]) {
            $acc[$k] = $home->accounts()->create(['name' => $name, 'type' => $type, 'opening_balance' => $opening]);
        }
        // Akun buatan sendiri di luar bawaan, dengan saldo awal.
        $home->ledgerAccounts()->create(['code' => '1-1600', 'name' => 'Uang jaminan sewa', 'type' => 'asset', 'section' => 'Aset lancar', 'opening_balance' => 1500000]);
        $cat = [];
        foreach ($home->categories()->with('parent')->get() as $c) {
            $cat[$c->parent ? $c->parent->name.'/'.$c->name : $c->name] = $c->id;
        }
        $for = $home->beneficiaries()->pluck('id', 'name');

        foreach ([['income', 'Gaji bulanan', 16500000, 'bank', 'Gaji/Gaji pokok', null, 1], ['expense', 'Listrik', 685000, 'bank', 'Tagihan & utilitas/Listrik', 'Rumah tangga', 5], ['expense', 'Internet rumah', 375000, 'bank', 'Internet & langganan/Internet rumah', 'Rumah tangga', 8], ['expense', 'Uang sekolah anak 1', 1250000, 'bank', 'Anak 1/Uang sekolah (SPP)', 'Anak 1', 3], ['expense', 'Daycare anak 2', 900000, 'bank', 'Anak 2/Pengasuh & daycare', 'Anak 2', 4]] as [$type, $desc, $amount, $a, $c, $b, $day]) {
            $date = $start->copy()->day($day);
            $home->recurring()->create(['type' => $type, 'description' => $desc, 'amount' => $amount, 'account_id' => $acc[$a]->id, 'category_id' => $cat[$c], 'beneficiary_id' => $b ? $for[$b] : null, 'frequency' => 'monthly', 'start_date' => $date, 'next_date' => $date]);
        }
        foreach ([['Rumah', 'property', 'none', null, 0, 650000000, 60], ['Sepeda motor', 'vehicle', 'straight_line', 96, 4000000, 22000000, 20], ['Laptop kerja', 'electronics', 'declining_balance', 48, 1500000, 14500000, 8], ['Kulkas', 'equipment', 'straight_line', 96, 0, 5400000, 30]] as [$name, $type, $method, $life, $salvage, $cost, $ago]) {
            $asset = $home->assets()->create(['name' => $name, 'type' => $type, 'method' => $method, 'useful_life_months' => $life, 'salvage_value' => $salvage, 'cost' => $cost, 'current_value' => $cost, 'acquired_at' => $start->copy()->subMonths($ago)]);
            if ($method === 'none') {
                $asset->valuations()->create(['date' => $start, 'value' => 720000000]);
            }
            $depreciation->sync($asset);
        }
        $loans = [];
        foreach ([['KPR rumah', 'mortgage', 'Bank contoh', 312000000, 8.5, 3650000, 10, 'payable'], ['Cicilan laptop', 'paylater', 'Paylater contoh', 5400000, 24, 650000, 20, 'payable'], ['Pinjaman saudara', 'personal', 'Saudara', 3000000, 0, 300000, null, 'receivable']] as [$name, $type, $party, $balance, $apr, $min, $due, $direction]) {
            $loans[] = $home->debts()->create(['name' => $name, 'type' => $type, 'counterparty' => $party, 'initial_balance' => $balance, 'balance' => $balance, 'apr' => $apr, 'minimum_payment' => $min, 'due_day' => $due, 'direction' => $direction, 'start_date' => $start]);
        }
        $fund = $home->investments()->create(['type' => 'mutual_fund', 'name' => 'Reksa dana indeks', 'kind' => 'index', 'manager' => 'Manajer investasi contoh', 'platform' => 'Platform contoh']);
        $gold = $home->investments()->create(['type' => 'gold', 'name' => 'Emas Galeri 24 10 gram', 'brand' => 'galeri24', 'unit_weight' => 10, 'platform' => 'Outlet Galeri 24']);
        $antam = $home->investments()->create(['type' => 'gold', 'name' => 'Emas Antam 2 gram', 'brand' => 'antam', 'unit_weight' => 2, 'platform' => 'Pegadaian']);
        $digital = $home->investments()->create(['type' => 'gold', 'name' => 'Tabungan Emas (Tring)', 'brand' => 'digital', 'platform' => 'Tring']);
        $stock = $home->investments()->create(['type' => 'stock', 'name' => 'PT Contoh Tbk', 'code' => 'CNTH', 'platform' => 'Sekuritas contoh', 'auto_price' => false]);
        $deposit = $home->investments()->create(['type' => 'deposit', 'name' => 'Deposito 12 bulan', 'platform' => 'Bank contoh', 'annual_rate' => 4.5, 'tax_rate' => 20, 'maturity_date' => $start->copy()->addYear(), 'rollover' => 'principal']);
        $investments->trade($gold, ['side' => 'buy', 'date' => $start, 'quantity' => 10, 'price' => 1980000, 'reference' => 'CONTOH-001']);
        $investments->trade($deposit, ['side' => 'buy', 'date' => $start, 'quantity' => 1, 'price' => 15000000]);
        $emergency = $home->goals()->create(['type' => 'emergency', 'name' => 'Dana darurat', 'target_amount' => 60000000]);
        $holiday = $home->goals()->create(['type' => 'saving', 'name' => 'Liburan keluarga', 'target_amount' => 12000000, 'target_date' => $real->copy()->addMonths(7)]);
        $emergency->entries()->create(['date' => $start, 'amount' => 24000000, 'note' => 'Tabungan']);

        $daily = [
            ['Belanja dapur/Lauk, sayur & buah', 'Rumah tangga', 'joint', 6, 45000, 160000, ['Pasar', 'Sayur dan buah', 'Ikan dan ayam']],
            ['Belanja dapur/Beras & bahan pokok', 'Rumah tangga', 'joint', 2, 180000, 340000, ['Beras dan minyak', 'Belanja mingguan']],
            ['Makan & minum/Makan di luar', 'Pribadi', 'wallet', 6, 18000, 45000, ['Makan siang', 'Sarapan']],
            ['Makan & minum/Kopi & camilan', 'Pribadi', 'wallet', 3, 18000, 40000, ['Kopi', 'Camilan']],
            ['Makan & minum/Makan di luar', 'Rumah tangga', 'card', 2, 140000, 320000, ['Makan bersama keluarga']],
            ['Transportasi/Bensin', 'Pribadi', 'wallet', 4, 25000, 60000, ['Bensin']],
            ['Transportasi/Parkir & tol', 'Pribadi', 'cash', 3, 3000, 15000, ['Parkir', 'Tol']],
            ['Anak 1/Uang saku & bekal', 'Anak 1', 'cash', 4, 20000, 50000, ['Uang saku', 'Bekal']],
            ['Anak 1/Les & ekstrakurikuler', 'Anak 1', 'joint', 1, 250000, 250000, ['Les renang']],
            ['Anak 2/Popok & susu', 'Anak 2', 'joint', 2, 120000, 280000, ['Popok', 'Susu']],
            ['Istri/Kosmetik & perawatan diri', 'Istri', 'card', 1, 120000, 300000, ['Perawatan diri']],
            ['Suami/Hobi & olahraga', 'Pribadi', 'wallet', 1, 50000, 150000, ['Futsal', 'Buku']],
            ['Kesehatan/Obat & vitamin', 'Rumah tangga', 'joint', 1, 75000, 200000, ['Apotek']],
            ['Hiburan & liburan/Rekreasi keluarga', 'Rumah tangga', 'wallet', 1, 60000, 200000, ['Bioskop', 'Tiket wisata']],
            ['Keluarga & sosial/Bantuan orang tua', 'Orang tua', 'bank', 1, 500000, 500000, ['Kiriman orang tua']],
            ['Keluarga & sosial/Infak & sedekah', 'Rumah tangga', 'cash', 2, 20000, 100000, ['Infak']],
        ];
        $budget = ['Gaji' => 16500000, 'Belanja dapur' => 1300000, 'Makan & minum' => 900000, 'Transportasi' => 250000, 'Tagihan & utilitas' => 750000, 'Anak 1' => 1700000, 'Anak 2' => 1400000, 'Istri' => 250000, 'Hiburan & liburan' => 200000];

        for ($m = 0; $m < 12; $m++) {
            $first = $start->copy()->addMonths($m);
            $last = $m === 11 ? $real->copy()->startOfDay() : $first->copy()->endOfMonth()->startOfDay();
            Carbon::setTestNow($last);
            $tx = function (int $day, array $data) use ($home, $wife, $acc, $for, $ledger, $first, $last) {
                $date = $first->copy()->day(min($day, $last->day));
                // Belanja rumah dan anak dicatat istri, sisanya suami.
                $hers = $data['account_id'] === $acc['joint']->id || in_array($data['beneficiary_id'] ?? null, [$for['Istri'], $for['Anak 1'], $for['Anak 2']]);
                $save = fn () => $ledger->save($home, ['date' => $date, ...$data]);
                $hers ? Tenant::as($wife->id, $save) : $save();
            };
            $tx(2, ['type' => 'transfer', 'account_id' => $acc['bank']->id, 'to_account_id' => $acc['joint']->id, 'amount' => 2600000, 'fee' => 2500, 'description' => 'Uang belanja']);
            $tx(2, ['type' => 'transfer', 'account_id' => $acc['bank']->id, 'to_account_id' => $acc['wallet']->id, 'amount' => 800000, 'fee' => 1000, 'description' => 'Isi saldo e-wallet']);
            $tx(3, ['type' => 'transfer', 'account_id' => $acc['bank']->id, 'to_account_id' => $acc['cash']->id, 'amount' => 350000, 'description' => 'Tarik tunai']);
            $tx(4, ['type' => 'transfer', 'account_id' => $acc['bank']->id, 'to_account_id' => $acc['save']->id, 'amount' => 1500000, 'description' => 'Menabung']);
            $tx(15, ['type' => 'transfer', 'account_id' => $acc['bank']->id, 'to_account_id' => $acc['card']->id, 'amount' => 750000, 'description' => 'Bayar kartu kredit']);
            foreach ($daily as [$c, $b, $a, $times, $min, $max, $names]) {
                for ($i = 0; $i < $times; $i++) {
                    $tx(mt_rand(1, 28), ['type' => 'expense', 'account_id' => $acc[$a]->id, 'category_id' => $cat[$c], 'beneficiary_id' => $for[$b], 'amount' => round(mt_rand($min, $max) / 500) * 500, 'description' => $names[mt_rand(0, count($names) - 1)]]);
                }
            }
            if ($m % 4 === 2) {
                $tx(18, ['type' => 'income', 'account_id' => $acc['bank']->id, 'category_id' => $cat['Usaha/Proyek & jasa lepas'], 'amount' => 2750000, 'description' => 'Proyek sampingan']);
            }
            foreach ($loans as $loan) {
                $loan->refresh();
                $interest = round($loan->balance * Debts::monthlyRate($loan));
                $principal = min((float) $loan->balance, $loan->minimum_payment - $interest);
                $day = $first->copy()->day(min($loan->due_day ?? 12, $last->day));
                if ($principal > 0) {
                    $debts->pay($loan, ['date' => $day, 'account_id' => $acc['bank']->id, 'principal' => $principal, 'interest' => $interest]);
                }
            }
            // Belanja paylater: satu dilunasi bulan berikutnya, satu dicicil tiga kali. Selisihnya menjadi bunga.
            if ($m === 7) {
                $shoes = $ledger->save($home, ['date' => $first->copy()->day(10), 'type' => 'expense', 'account_id' => $acc['later']->id, 'category_id' => $cat['Anak 1/Seragam & sepatu'], 'amount' => 420000, 'description' => 'Sepatu sekolah']);
            }
            if ($m === 8) {
                $bills->pay($home, $acc['later'], ['date' => $first->copy()->day(5), 'from_account_id' => $acc['bank']->id, 'transaction_id' => $shoes->id, 'paid' => 432400]);
            }
            if ($m === 9) {
                $fan = $ledger->save($home, ['date' => $first->copy()->day(11), 'type' => 'expense', 'account_id' => $acc['later']->id, 'category_id' => $cat['Tempat tinggal/Perabot & peralatan rumah'], 'beneficiary_id' => $for['Rumah tangga'], 'amount' => 900000, 'description' => 'Kipas dan rak dapur']);
            }
            if ($m > 9) {
                $bills->pay($home, $acc['later'], ['date' => $first->copy()->day(5), 'from_account_id' => $acc['bank']->id, 'transaction_id' => $fan->id, 'paid' => 326550, 'principal' => 300000]);
            }
            $price = round(1500 * (1 + $m * 0.009 + mt_rand(-15, 15) / 1000), 2);
            $investments->trade($fund, ['side' => 'buy', 'date' => $first->copy()->day(min(6, $last->day)), 'quantity' => round(1000000 / $price, 4), 'price' => $price, 'account_id' => $acc['bank']->id]);
            // Emas dinilai dengan harga jual kembali, sehingga lebih rendah dari harga toko saat dibeli.
            if ($m === 2 || $m === 7) {
                $investments->trade($antam, ['side' => 'buy', 'date' => $first->copy()->day(12), 'quantity' => 2, 'price' => $m === 2 ? 2480000 : 2210000, 'account_id' => $acc['bank']->id, 'reference' => 'CONTOH-00'.($m === 2 ? 2 : 3)]);
            }
            if (in_array($m, [1, 5, 9])) {
                $investments->trade($digital, ['side' => 'buy', 'date' => $first->copy()->day(9), 'quantity' => 0.25, 'price' => 2060000 + $m * 18000, 'account_id' => $acc['bank']->id]);
            }
            if ($m === 3 || $m === 6) {
                $investments->trade($stock, ['side' => 'buy', 'date' => $first->copy()->day(14), 'quantity' => 200, 'price' => $m === 3 ? 4350 : 3980, 'fee' => 1500, 'account_id' => $acc['bank']->id]);
            }
            if ($m === 10) {
                $investments->income($stock, ['amount' => 42000, 'date' => $first->copy()->day(20), 'account_id' => $acc['bank']->id]);
            }
            foreach ([[$gold, 1905000 + $m * 23500], [$antam, 2230000 - $m * 8000], [$digital, 1990000 + $m * 15000], [$stock, 4400 - $m * 28 + ($m % 3) * 45]] as [$i, $market]) {
                if ($i->trades()->exists()) {
                    $i->refresh()->setPrice($last, $market);
                }
            }
            $emergency->entries()->create(['date' => $last, 'amount' => 1000000, 'note' => 'Tabungan']);
            $holiday->entries()->create(['date' => $last, 'amount' => 400000]);
            foreach ($budget as $name => $amount) {
                $home->budgets()->create(['category_id' => $cat[$name], 'period' => $first, 'amount' => $amount]);
            }
            $recurring->run($home);
            $depreciation->syncAll($home);
            $netWorth->snapshot($home);
        }
        foreach ([['Bima Contoh', 'husband', '1988-03-12', 'Karyawan', 'Pribadi'], ['Rina Contoh', 'wife', '1990-08-25', 'Wiraswasta', 'Istri'], ['Dito Contoh', 'child', '2016-05-09', 'Sekolah dasar', 'Anak 1'], ['Lala Contoh', 'child', '2022-11-17', null, 'Anak 2']] as [$name, $relation, $birth, $job, $b]) {
            $home->members()->create(['name' => $name, 'relation' => $relation, 'birth_date' => $birth, 'occupation' => $job, 'beneficiary_id' => $for[$b]]);
        }
        $home->financialProfile()->create(['income_type' => 'fixed', 'retire_age' => 56, 'health' => 'bpjs', 'life_cover' => 500000000]);
        Carbon::setTestNow();
        // Daftar harga Galeri 24 dan Pegadaian per 31 Desember 2026: berat => [harga toko, harga jual kembali].
        foreach ([
            'GALERI 24' => ['1' => [2302000, 2167000], '2' => [4548000, 4325000], '5' => [11285000, 10813000], '10' => [22510000, 21627000], '25' => [55972000, 53801000], '50' => [111855000, 107602000], '100' => [223598000, 215205000]],
            'ANTAM' => ['2' => [4836000, 4286000], '3' => [7228000, 6430000], '5' => [12013000, 10717000], '10' => [23970000, 21434000], '25' => [59796000, 53321000], '50' => [119512000, 106642000], '100' => [238944000, 213285000]],
            'ANTAM NON PEGADAIAN' => ['1' => [2306000, 2041000], '2' => [4536000, 4083000], '5' => [11263000, 10209000], '10' => [22426000, 20418000], '25' => [55928000, 51047000], '50' => [111800000, 102094000], '100' => [223378000, 204189000]],
            'UBS' => ['1' => [2324000, 2143000], '2' => [4612000, 4286000], '5' => [11395000, 10717000], '10' => [22671000, 21434000], '25' => [56566000, 53321000], '50' => [112899000, 106642000], '100' => [225709000, 213285000]],
            'LOTUS ARCHI' => ['1' => [2333000, 2143000], '5' => [11437000, 10717000], '10' => [22808000, 21434000], '25' => [56738000, 53321000], '50' => [113345000, 106642000], '100' => [226611000, 213285000]],
            'PEGADAIAN DIGITAL' => ['0.01' => [22240, 21570]],
        ] as $symbol => $weights) {
            foreach ($weights as $w => [$store, $price]) {
                MarketPrice::updateOrCreate(['kind' => 'gold', 'symbol' => $symbol, 'weight' => (float) $w], ['price' => $price, 'store_price' => $store, 'date' => '2026-12-31', 'source' => $symbol === 'PEGADAIAN DIGITAL' ? 'Pegadaian' : 'Galeri 24']);
            }
        }
        $home->investments()->where('type', 'gold')->get()->each(fn ($i) => $feed->apply($i));
        $netWorth->snapshot($home);
        $this->privateBook($wife->id, $start, $ledger, ['Rekening pribadi Rina', 'bank', 2400000], ['Tabungan kejutan', 3000000, 900000], [['income', 'Usaha istri', 1200000, 'Pesanan kue'], ['expense', 'Kosmetik & perawatan diri', 185000, 'Salon'], ['expense', 'Arisan & kegiatan sosial', 200000, 'Arisan']], share: true);
        $this->privateBook($user->id, $start, $ledger, ['Dompet pribadi Bima', 'ewallet', 900000], null, [['expense', 'Hobi & olahraga', 95000, 'Sewa lapangan']]);
        // Tempat uang saku anak dibuat orang tuanya, lalu anak mencatat sendiri.
        $this->privateBook($child->id, $start, $ledger, ['Uang saku', 'cash', 50000], ['Sepeda baru', 1500000, 420000], [['income', 'Hadiah & pemberian', 150000, 'Uang saku bulanan'], ['expense', 'Kopi & camilan', 35000, 'Jajan'], ['expense', 'Mainan & hiburan', 25000, 'Kartu mainan']], opener: $user->id);
        // Uang dari rekening keluarga ke rekening pribadi: keluarga hanya melihat "Dana ke rekening pribadi".
        $private = Tenant::in($user->id, fn () => $home->accounts()->value('id'));
        $ledger->save($home, ['type' => 'transfer', 'date' => $real->copy()->startOfMonth(), 'account_id' => $acc['cash']->id, 'to_account_id' => $private, 'amount' => 100000, 'description' => 'Isi dompet pribadi']);
        $netWorth->snapshot($home);
    }

    /** Rekening pribadi dengan tiga bulan catatan. */
    private function privateBook(string $user, Carbon $start, Ledger $ledger, array $account, ?array $goal, array $rows, bool $share = false, ?string $opener = null): void
    {
        $a = Tenant::as($opener ?? $user, fn () => Tenant::in($user, fn () => book()->accounts()->create(['name' => $account[0], 'type' => $account[1], 'opening_balance' => $account[2], 'share_total' => $share])));
        Tenant::as($user, fn () => Tenant::in($user, function () use ($start, $ledger, $goal, $rows, $a) {
            $home = book();
            for ($m = 9; $m < 12; $m++) {
                foreach ($rows as $n => [$type, $category, $amount, $text]) {
                    $date = min($start->copy()->addMonths($m)->day(2 + $n * 3), today());
                    $ledger->save($home, ['type' => $type, 'date' => $date, 'account_id' => $a->id, 'category_id' => $home->categories()->where('type', $type)->where('name', $category)->value('id'), 'amount' => $amount, 'description' => $text]);
                }
            }
            $goal && $home->goals()->create(['type' => 'saving', 'name' => $goal[0], 'target_amount' => $goal[1]])->entries()->create(['date' => today(), 'amount' => $goal[2]]);
        }));
    }
}
