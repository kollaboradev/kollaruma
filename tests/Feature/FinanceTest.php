<?php

namespace Tests\Feature;

use App\Models\Account;
use App\Models\Asset;
use App\Models\CreditPayment;
use App\Models\Debt;
use App\Models\Investment;
use App\Models\Transaction;
use App\Models\Household;
use App\Models\User;
use Database\Factories\UserFactory;
use App\Services\Accounting\Analysis;
use App\Services\Accounting\Journal;
use App\Services\Accounting\Reports;
use App\Services\Consultant\Consultant;
use App\Services\Consultant\Narrator;
use App\Services\Debts;
use App\Services\Depreciation;
use App\Services\EmergencyFund;
use App\Services\Ledger;
use App\Services\NetWorth;
use App\Services\PriceFeed;
use App\Services\Recurring;
use App\Support\Brands;
use App\Auth\UserProvider;
use App\Support\Pdf;
use App\Support\Tenant;
use Illuminate\Http\Client\Factory;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\Http;
use Tests\FreshDatabase;
use Tests\TestCase;

class FinanceTest extends TestCase
{
    use FreshDatabase;

    private User $user;

    private Household $home;

    protected function setUp(): void
    {
        parent::setUp();
        Carbon::setTestNow('2026-06-15 10:00:00');
        $this->user = UserFactory::owner();
        $this->actingAs($this->user);
        $this->home = book();
    }

    private function account(string $name, float $opening = 0, string $type = 'bank'): string
    {
        return $this->home->accounts()->create(['name' => $name, 'type' => $type, 'opening_balance' => $opening])->id;
    }

    private function category(string $name): string
    {
        return $this->home->categories()->whereNull('parent_id')->where('name', $name)->value('id');
    }

    private function balance(string $id): float
    {
        return app(Ledger::class)->accounts($this->home, true)->firstWhere('id', $id)->balance;
    }

    private function net(): float
    {
        return app(NetWorth::class)->current($this->home)['net_worth'];
    }

    public function test_income_expense_and_transfer_with_fee_move_balances(): void
    {
        $a = $this->account('A', 1000000);
        $b = $this->account('B');
        $base = ['date' => '2026-06-10', 'account_id' => $a];
        $this->post('/transaksi', $base + ['type' => 'income', 'amount' => '500000', 'category_id' => $this->category('Gaji')])->assertSessionHasNoErrors();
        $this->post('/transaksi', $base + ['type' => 'expense', 'amount' => '200000.50', 'category_id' => $this->category('Transportasi')])->assertSessionHasNoErrors();
        $this->post('/transaksi', $base + ['type' => 'transfer', 'amount' => '300000', 'to_account_id' => $b, 'fee' => '2500'])->assertSessionHasNoErrors();
        $this->assertSame(997499.5, $this->balance($a));
        $this->assertSame(300000.0, $this->balance($b));
        $this->assertSame(1297499.5, $this->net());

        // Mengubah transfer memperbarui biaya adminnya; menghapus transfer ikut menghapus biayanya.
        $transfer = Transaction::where('type', 'transfer')->first();
        $this->put("/transaksi/{$transfer->id}", $base + ['type' => 'transfer', 'amount' => '100000', 'to_account_id' => $b, 'fee' => '1000'])->assertSessionHasNoErrors();
        $this->assertSame(1198999.5, $this->balance($a));
        $this->delete("/transaksi/{$transfer->id}");
        $this->assertSame(1299999.5, $this->balance($a));
        $this->assertSame(0.0, $this->balance($b));
    }

    public function test_transaction_validation(): void
    {
        $a = $this->account('A');
        $other = UserFactory::owner();
        $foreign = Tenant::as($other->id, fn () => Account::value('id'));
        $ok = ['type' => 'expense', 'amount' => 1000, 'date' => '2026-06-10', 'account_id' => $a, 'category_id' => $this->category('Transportasi')];
        $this->post('/transaksi', ['date' => '2026-06-16'] + $ok)->assertSessionHasErrors('date');
        $this->post('/transaksi', ['amount' => 0] + $ok)->assertSessionHasErrors('amount');
        $this->post('/transaksi', ['account_id' => $foreign] + $ok)->assertSessionHasErrors('account_id');
        $this->post('/transaksi', ['category_id' => $this->category('Gaji')] + $ok)->assertSessionHasErrors('category_id');
        $this->post('/transaksi', ['type' => 'transfer', 'to_account_id' => $a] + $ok)->assertSessionHasErrors('to_account_id');
        $this->assertSame(0, Transaction::count());
    }

    public function test_straight_line_depreciation(): void
    {
        $this->post('/aset', ['name' => 'Printer', 'type' => 'equipment', 'acquired_at' => '2026-01-15', 'cost' => 24000000, 'method' => 'straight_line', 'useful_life_months' => 36, 'salvage_value' => 0])->assertSessionHasNoErrors();
        $asset = Asset::first();
        $schedule = app(Depreciation::class)->schedule($asset);
        $this->assertSame(666666.67, $schedule[0]['amount']);
        $this->assertEqualsWithDelta(24000000, array_sum(array_column($schedule, 'amount')), 0.001);
        $this->assertSame(0.0, (float) end($schedule)['book_value']);
        // Lima bulan penuh berlalu: 15 Feb s.d. 15 Jun.
        $this->assertSame(5, $asset->depreciations()->count());
        $this->assertSame('20666666.67', $asset->current_value);

        app(Depreciation::class)->syncAll($this->home);
        $this->assertSame(5, $asset->depreciations()->count());
        Carbon::setTestNow('2030-01-01');
        app(Depreciation::class)->syncAll($this->home);
        $this->assertSame(36, $asset->depreciations()->count());
        $this->assertSame('0.00', $asset->fresh()->current_value);
    }

    public function test_declining_balance_never_drops_below_salvage(): void
    {
        $asset = new Asset(['method' => 'declining_balance', 'useful_life_months' => 48, 'cost' => 14500000, 'salvage_value' => 1500000, 'acquired_at' => '2026-01-31']);
        $s = app(Depreciation::class)->schedule($asset);
        $this->assertGreaterThan($s[40]['amount'], $s[0]['amount']);
        $this->assertEqualsWithDelta(1500000, end($s)['book_value'], 0.001);
        $this->assertGreaterThanOrEqual(0, min(array_column($s, 'amount')));
        $this->assertSame('2026-02-28', $s[0]['date']->toDateString());
        $this->assertSame('2026-03-31', $s[1]['date']->toDateString());
    }

    public function test_buying_and_selling_an_asset_keeps_net_worth_consistent(): void
    {
        $a = $this->account('A', 50000000);
        $this->post('/aset', ['name' => 'Motor', 'type' => 'vehicle', 'acquired_at' => '2026-06-15', 'cost' => 20000000, 'method' => 'straight_line', 'useful_life_months' => 40, 'salvage_value' => 0, 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertSame(30000000.0, $this->balance($a));
        $this->assertSame(50000000.0, $this->net());
        $asset = Asset::first();
        Carbon::setTestNow('2026-08-20');
        $this->post("/aset/{$asset->id}/jual", ['sold_at' => '2026-08-20', 'sold_price' => 18500000, 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertSame('19000000.00', $asset->fresh()->current_value);
        $this->assertSame(48500000.0, $this->net());
        $this->get("/aset/{$asset->id}")->assertOk()->assertSee('rugi');
        $this->delete("/aset/{$asset->id}");
        $this->assertSame(50000000.0, $this->balance($a));
    }

    public function test_debt_payment_splits_principal_and_interest(): void
    {
        $a = $this->account('A', 5000000);
        $this->post('/utang', ['direction' => 'payable', 'name' => 'Pinjaman', 'type' => 'personal', 'purpose' => 'consumptive', 'start_date' => '2026-06-01', 'initial_balance' => 2000000, 'apr' => 12, 'minimum_payment' => 500000, 'account_id' => $a])->assertSessionHasNoErrors();
        $debt = Debt::first();
        $this->assertSame(7000000.0, $this->balance($a));
        $this->assertSame(5000000.0, $this->net());
        $pay = ['date' => '2026-06-15', 'account_id' => $a];
        $this->post("/utang/{$debt->id}/bayar", $pay + ['principal' => 480000, 'interest' => 20000])->assertSessionHasNoErrors();
        $this->assertSame(6500000.0, $this->balance($a));
        $this->assertSame('1520000.00', $debt->fresh()->balance);
        $this->assertSame(4980000.0, $this->net());
        $this->assertEquals(20000, Transaction::where('type', 'expense')->sum('amount'));
        $this->post("/utang/{$debt->id}/bayar", $pay + ['principal' => 1520001])->assertSessionHasErrors('principal');
        $this->delete("/utang/{$debt->id}/bayar/{$debt->payments()->value('id')}");
        $this->assertSame('2000000.00', $debt->fresh()->balance);
        $this->assertSame(5000000.0, $this->net());
        $this->delete("/utang/{$debt->id}");
        $this->assertSame(5000000.0, $this->balance($a));
    }

    public function test_payoff_strategies(): void
    {
        $make = fn ($name, $balance, $apr, $min) => new Debt(['name' => $name, 'balance' => $balance, 'apr' => $apr, 'minimum_payment' => $min, 'type' => 'personal']);
        $service = app(Debts::class);
        $this->assertSame(['months' => 10, 'interest' => 0.0, 'order' => ['A' => 10]], $service->simulate([$make('A', 1000, 0, 100)], 'minimum'));
        $list = [$make('Kecil', 1000000, 6, 100000), $make('Mahal', 5000000, 36, 300000)];
        $snow = $service->simulate($list, 'snowball', 500000);
        $ava = $service->simulate($list, 'avalanche', 500000);
        $min = $service->simulate($list, 'minimum');
        $this->assertSame('Kecil', array_key_first($snow['order']));
        $this->assertLessThanOrEqual($snow['interest'], $ava['interest']);
        $this->assertGreaterThan($snow['months'], $min['months']);
        $this->assertNull($service->simulate([$make('Z', 1000000, 60, 10000)], 'minimum')['months']);
    }

    public function test_investment_average_cost_and_realized_gain(): void
    {
        $a = $this->account('A', 10000000);
        $this->post('/investasi', ['type' => 'stock', 'code' => 'cnth', 'date' => '2026-06-01', 'quantity' => 100, 'price' => 1000, 'account_id' => $a])->assertSessionHasNoErrors();
        $i = Investment::first();
        $this->post("/investasi/{$i->id}/transaksi", ['side' => 'buy', 'date' => '2026-06-02', 'quantity' => 100, 'price' => 2000, 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertSame(1500.0, $i->fresh()->avg_cost);
        $this->post("/investasi/{$i->id}/transaksi", ['side' => 'sell', 'date' => '2026-06-03', 'quantity' => 50, 'price' => 1800, 'fee' => 500, 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertEquals(14500, $i->trades()->where('side', 'sell')->value('realized_gain'));
        $this->assertSame(10000000.0 - 300000 + 89500, $this->balance($a));
        $this->assertSame(150.0, $i->fresh()->quantity);
        $this->post("/investasi/{$i->id}/transaksi", ['side' => 'sell', 'date' => '2026-06-04', 'quantity' => 151, 'price' => 1800])->assertSessionHasErrors('quantity');
        $this->assertSame(3, $i->trades()->count());
        $this->post("/investasi/{$i->id}/harga", ['current_price' => 2200.5])->assertSessionHasNoErrors();
        $this->assertSame(330075.0, $i->fresh()->value());
        // Pembelian yang sudah terjual tidak boleh dihapus.
        $this->delete("/investasi/{$i->id}/transaksi/{$i->trades()->orderBy('id')->reorder('id')->value('id')}")->assertSessionDoesntHaveErrors();
        $this->assertSame(50.0, $i->fresh()->quantity);
    }

    private function goldFeed(float $antam = 21434000): void
    {
        config(['finance.prices.gold_url' => 'https://emas.test/bar', 'finance.prices.digital_gold_url' => 'https://emas.test/digital', 'finance.prices.stock_url' => 'https://saham.test', 'finance.prices.crypto_url' => 'https://kripto.test/p']);
        $row = fn ($m, $w, $s, $b) => ['materialType' => $m, 'weight' => $w, 'sellPrice' => $s, 'buybackPrice' => $b, 'recordedDate' => '2026-06-15'];
        Http::swap(new Factory);
        Http::fake([
            'emas.test/bar' => Http::response(['data' => [$row('ANTAM', 10, 23970000, $antam), $row('ANTAM', 1, 0, 0), $row('GALERI 24', 10, 22510000, 21627000)]]),
            'emas.test/digital' => Http::response(['data' => [$row('unknown', 0.01, 22240, 21570)]]),
            'saham.test/CNTH.JK*' => Http::response(['chart' => ['result' => [['meta' => ['currency' => 'IDR', 'regularMarketPrice' => 4100, 'regularMarketTime' => now()->timestamp]]]]]),
            'kripto.test/*' => Http::response(['btc' => ['idr' => 1500000000]]),
        ]);
    }

    public function test_gold_is_valued_per_brand_and_gains_stay_out_of_profit_until_sold(): void
    {
        $this->goldFeed();
        $a = $this->account('A', 100000000);
        $buy = ['type' => 'gold', 'brand' => 'antam', 'unit_weight' => 10, 'pieces' => 2, 'price' => 20000000, 'date' => '2026-05-02', 'account_id' => $a, 'reference' => 'A-1'];
        $this->post('/investasi', $buy)->assertSessionHasNoErrors();
        $this->post('/investasi', ['date' => '2026-06-01', 'pieces' => 1, 'price' => 23000000, 'reference' => 'A-2'] + $buy)->assertSessionHasNoErrors();
        $this->post('/investasi', ['type' => 'gold', 'brand' => 'digital', 'quantity' => 0.5, 'total' => 1100000, 'date' => '2026-06-01', 'account_id' => $a])->assertSessionHasNoErrors();
        $this->post('/investasi/perbarui-harga')->assertSessionHasNoErrors()->assertSessionHas('status');
        // Merek dan berat yang sama menjadi satu catatan dengan dua pembelian.
        $this->assertSame(2, Investment::count());
        $bar = Investment::where('brand', 'antam')->first();
        $this->assertSame('Emas Antam 10 gram', $bar->name);
        $this->assertSame([30.0, 2143400.0, 64302000.0, 2397000.0], [$bar->quantity, $bar->current_price, $bar->value(), $bar->store_price]);
        $this->assertSame([2868000.0, -1566000.0], array_column($bar->lots(), 'gain'));
        $this->assertSame(1078500.0, Investment::where('brand', 'digital')->first()->value());
        $this->get("/investasi/{$bar->id}")->assertOk()->assertSee('Naik Rp2.868.000')->assertSee('Turun Rp1.566.000')->assertSee('A-2');

        $cell = fn (string $slug, string $label, int $n) => collect((new Reports($this->home, '2026-06-01', '2026-06-30'))->make($slug)['rows'])->last(fn ($r) => in_array($label, $r['cells'], true))['cells'][$n] ?? null;
        $this->assertEquals(0, $cell('laba-rugi', 'Surplus (defisit) bersih', 2));
        $this->assertEquals(1302000 - 21500, $cell('posisi-keuangan', 'Untung/rugi investasi belum terealisasi', 2));
        $this->assertEquals(65380500, $cell('rincian-investasi', 'Jumlah', 8));
        // Setelah dijual, selisihnya pindah ke laba rugi: 21.434.000 - modal rata-rata 21.000.000.
        $this->post("/investasi/{$bar->id}/transaksi", ['side' => 'sell', 'date' => '2026-06-15', 'pieces' => 1, 'price' => 21434000, 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertEquals(434000, $cell('laba-rugi', 'Surplus (defisit) bersih', 2));
        $this->assertEquals(868000 - 21500, $cell('posisi-keuangan', 'Untung/rugi investasi belum terealisasi', 2));
        $this->assertSame(['sold' => 10.0, 'quantity' => 10.0], ['sold' => $bar->fresh()->lots()[0]->sold, 'quantity' => $bar->fresh()->lots()[0]->quantity]);
        $this->post("/investasi/{$bar->id}/transaksi", ['side' => 'sell', 'date' => '2026-06-15', 'pieces' => 3, 'price' => 1])->assertSessionHasErrors('quantity');
        // Harga yang tidak masuk akal diabaikan.
        $this->goldFeed(21434);
        $this->post('/investasi/perbarui-harga')->assertSessionHasNoErrors();
        $this->assertSame(2143400.0, $bar->fresh()->current_price);
    }

    public function test_prices_for_stock_and_crypto_and_failed_source(): void
    {
        $this->goldFeed();
        $this->post('/investasi', ['type' => 'stock', 'code' => 'cnth', 'quantity' => 200, 'price' => 4000, 'date' => '2026-06-01'])->assertSessionHasNoErrors();
        $this->post('/investasi', ['type' => 'crypto', 'code' => 'Bitcoin', 'quantity' => 0.001, 'total' => 1400000, 'date' => '2026-06-01'])->assertSessionHasNoErrors();
        $this->assertSame(['updated' => 2, 'failed' => []], app(PriceFeed::class)->run());
        $this->assertSame([820000.0, 1500000.0], Investment::orderBy('id')->get()->map->value()->all());
        // Jumlah kepemilikan tidak pernah dikirim ke sumber harga.
        Http::assertNotSent(fn ($r) => str_contains($r->url(), '200') || str_contains($r->url(), '0.001'));
        Http::swap(new Factory);
        Http::fake(['*' => Http::response('', 500)]);
        $this->post('/investasi/perbarui-harga')->assertSessionHasErrors('prices');
        $this->assertSame(820000.0, Investment::where('type', 'stock')->first()->value());
    }

    public function test_fund_deposit_dividend_and_partial_sale(): void
    {
        $a = $this->account('A', 50000000);
        $this->post('/investasi', ['type' => 'mutual_fund', 'name' => 'Dana', 'kind' => 'index', 'nav' => 1600, 'total' => 1000000, 'date' => '2026-06-01', 'account_id' => $a])->assertSessionHasNoErrors();
        $fund = Investment::first();
        $this->assertSame([625.0, 1600.0], [$fund->quantity, $fund->avg_cost]);
        $this->post("/investasi/{$fund->id}/hasil", ['amount' => 50000, 'date' => '2026-06-10', 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertSame('4-1401', Transaction::where('type', 'income')->first()->category->code);

        $this->post('/investasi', ['type' => 'deposit', 'name' => 'Deposito', 'total' => 10000000, 'annual_rate' => 5, 'tax_rate' => 20, 'maturity_date' => '2026-07-01', 'date' => '2026-06-01', 'account_id' => $a])->assertSessionHasNoErrors();
        $dep = Investment::where('type', 'deposit')->first();
        $this->assertEqualsWithDelta(10000000 * 0.05 * 14 / 365 * 0.8, $dep->load('trades')->accrued(), 0.01);
        $this->post("/investasi/{$dep->id}/transaksi", ['side' => 'sell', 'principal' => 4000000, 'interest' => 30000, 'date' => '2026-06-15', 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertSame(6000000.0, $dep->fresh()->value());
        $this->assertEquals(0, $dep->trades()->where('side', 'sell')->value('realized_gain'));
        $this->post("/investasi/{$dep->id}/transaksi", ['side' => 'sell', 'principal' => 6000000, 'date' => '2026-06-15', 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertSame(0.0, $dep->fresh()->quantity);
        $this->assertSame(50000000.0 - 1000000 + 50000 + 30000, $this->balance($a));

        $this->post('/investasi', ['type' => 'business', 'name' => 'Warung', 'total' => 8000000, 'date' => '2026-06-01', 'account_id' => $a])->assertSessionHasNoErrors();
        $shop = Investment::where('type', 'business')->first();
        $this->post("/investasi/{$shop->id}/harga", ['current_price' => 9000000])->assertSessionHasNoErrors();
        $this->post("/investasi/{$shop->id}/transaksi", ['side' => 'sell', 'share' => 25, 'total' => 2300000, 'date' => '2026-06-15', 'account_id' => $a])->assertSessionHasNoErrors();
        $this->assertEquals(300000, $shop->trades()->where('side', 'sell')->value('realized_gain'));
        $journal = new Journal($this->home);
        $this->assertSame(0, array_sum($journal->balances(null, '2026-12-31')));
        $this->assertEqualsWithDelta($this->net(), -array_sum(array_intersect_key($journal->balances(null, '2026-12-31'), array_filter($journal->coa->accounts, fn ($c) => in_array($c->type, ['equity', 'oci', 'income', 'expense'])))) / 100, 0.02);
    }

    public function test_recurring_keeps_month_end_and_runs_once(): void
    {
        Carbon::setTestNow('2026-01-31');
        $a = $this->account('A', 100000);
        $this->post('/rutin', ['type' => 'expense', 'description' => 'Sewa', 'amount' => 1000, 'account_id' => $a, 'category_id' => $this->category('Tempat tinggal'), 'frequency' => 'monthly', 'start_date' => '2026-01-31'])->assertSessionHasNoErrors();
        Carbon::setTestNow('2026-04-30');
        $service = app(Recurring::class);
        $this->assertSame(3, $service->run($this->home));
        $this->assertSame(0, $service->run($this->home));
        $this->assertSame(['2026-01-31', '2026-02-28', '2026-03-31', '2026-04-30'], Transaction::orderBy('date')->get()->map(fn ($t) => $t->date->toDateString())->all());
        $r = $this->home->recurring()->first();
        $this->post("/rutin/{$r->id}/status");
        Carbon::setTestNow('2026-08-15');
        $this->post("/rutin/{$r->id}/status");
        $this->assertSame(4, Transaction::count());
        $this->assertSame('2026-08-31', $r->fresh()->next_date->toDateString());
    }

    public function test_budget_save_copy_and_overspend(): void
    {
        $id = $this->category('Transportasi');
        $this->put('/anggaran', ['month' => '2026-05', 'budget' => [$id => 500000]])->assertSessionHasNoErrors();
        $this->post('/anggaran/salin', ['month' => '2026-06']);
        $this->assertEquals(500000, $this->home->budgets()->whereDate('period', '2026-06-01')->value('amount'));
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 600000, 'date' => '2026-06-30', 'account_id' => $this->account('A', 1000000), 'category_id' => $id]);
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 600000, 'date' => '2026-06-01', 'account_id' => $this->account('B', 1000000), 'category_id' => $id]);
        $this->get('/anggaran?month=2026-06')->assertSee('Lewat Rp100.000');
        $this->put('/anggaran', ['month' => '2026-06', 'budget' => [$this->category('Gaji') => 2000000]])->assertSessionHasNoErrors();
        $this->get('/anggaran?month=2026-06')->assertSee('Rp1.500.000')->assertSee('75% dari');
        $this->put('/anggaran', ['month' => '2026-06', 'budget' => [$id => '', $this->category('Gaji') => '']]);
        $this->assertSame(1, $this->home->budgets()->count());
    }

    public function test_goals_and_emergency_months(): void
    {
        $this->assertSame([3, 5, 12], [EmergencyFund::months('stable', 0), EmergencyFund::months('stable', 1), EmergencyFund::months('unstable', 4)]);
        $goal = $this->home->goals()->create(['type' => 'saving', 'name' => 'Liburan', 'target_amount' => 1000]);
        $e = ['date' => '2026-06-15'];
        $this->post("/target/{$goal->id}/alokasi", $e + ['kind' => 'add', 'amount' => 400])->assertSessionHasNoErrors();
        $this->post("/target/{$goal->id}/alokasi", $e + ['kind' => 'withdraw', 'amount' => 500])->assertSessionHasErrors('amount');
        $this->assertEquals(400, $goal->entries()->sum('amount'));
    }

    public function test_used_records_cannot_be_deleted(): void
    {
        $a = $this->account('A', 1000000);
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 1, 'date' => '2026-06-01', 'account_id' => $a, 'category_id' => $this->category('Hiburan & liburan')]);
        $this->delete("/rekening/$a")->assertSessionHasErrors('delete');
        $this->delete('/kategori/'.$this->category('Hiburan & liburan'))->assertSessionHasErrors('delete');
        // Rekening yang hanya dipakai lewat transaksi investasi/aset juga tertahan.
        $b = $this->account('B', 1000000);
        $this->post('/aset', ['name' => 'X', 'type' => 'other', 'acquired_at' => '2026-06-01', 'cost' => 5, 'method' => 'none', 'account_id' => $b]);
        $this->delete("/rekening/$b")->assertSessionHasErrors('delete');
    }

    public function test_csv_export_neutralises_formulas(): void
    {
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 1, 'date' => '2026-06-01', 'account_id' => $this->account('A', 1000000), 'category_id' => $this->category('Hiburan & liburan'), 'description' => '=1+1']);
        $csv = $this->get('/transaksi/ekspor?month=2026-06')->assertOk()->streamedContent();
        $this->assertStringContainsString("'=1+1", $csv);
    }

    public function test_every_page_renders_with_demo_data(): void
    {
        Carbon::setTestNow();
        auth()->logout();
        $this->seed();
        $this->actingAs(UserProvider::findByEmail('demo@example.com'));
        $demo = book();
        $urls = ['/', '/analisa', '/transaksi', '/transaksi?month=&q=kopi', '/rekening', '/kategori', '/anggaran', '/aset', '/investasi', '/investasi/jual', '/aset/jual', '/utang?extra=500000', '/target', '/rutin', '/laporan', '/profil', '/peran', '/aktivitas'];
        foreach (['rekening', 'kategori', 'peruntukan', 'aset', 'utang', 'investasi', 'target', 'rutin'] as $p) {
            $urls[] = "/$p/create";
        }
        foreach (array_keys(Reports::LIST) as $slug) {
            array_push($urls, "/laporan/$slug", "/laporan/$slug?from=2026-02&to=2026-03", "/laporan/$slug/excel");
        }
        array_push($urls, '/laporan/excel', '/laporan/buku-besar?akun=semua');
        foreach (['aset' => $demo->assets(), 'utang' => $demo->debts(), 'investasi' => $demo->investments(), 'target' => $demo->goals()] as $p => $q) {
            foreach ($q->pluck('id') as $id) {
                array_push($urls, "/$p/$id", "/$p/$id/edit");
            }
        }
        $urls[] = '/transaksi/'.$demo->transactions()->where('type', 'transfer')->value('id').'/edit';
        $urls[] = '/rutin/'.$demo->recurring()->value('id').'/edit';
        foreach ($urls as $url) {
            $this->get($url)->assertOk();
        }
    }

    public function test_books_balance_and_match_net_worth(): void
    {
        Carbon::setTestNow();
        auth()->logout();
        $this->seed();
        $this->actingAs(UserProvider::findByEmail('demo@example.com'));
        $demo = book();
        $a = $demo->accounts()->where('name', 'BCA utama')->value('id');
        $today = today()->toDateString();
        // Kasus yang tidak ada di data contoh: jual aset, jual sebagian investasi, pinjaman baru, piutang baru.
        $motor = $demo->assets()->where('name', 'Sepeda motor')->value('id');
        $this->post("/aset/$motor/jual", ['sold_at' => $today, 'sold_price' => 15000000, 'account_id' => $a])->assertSessionHasNoErrors();
        $fund = $demo->investments()->where('type', 'mutual_fund')->value('id');
        $this->post("/investasi/$fund/transaksi", ['side' => 'sell', 'date' => $today, 'quantity' => 1234.5678, 'price' => 1712.3456, 'fee' => 1500, 'account_id' => $a])->assertSessionHasNoErrors();
        $debt = ['type' => 'personal', 'purpose' => 'consumptive', 'start_date' => $today, 'initial_balance' => 2500000, 'apr' => 0, 'minimum_payment' => 0, 'account_id' => $a];
        $this->post('/utang', ['direction' => 'payable', 'name' => 'Baru'] + $debt)->assertSessionHasNoErrors();
        $this->post('/utang', ['direction' => 'receivable', 'name' => 'Dipinjam'] + $debt)->assertSessionHasNoErrors();

        [$from, $to] = [today()->startOfYear()->toDateString(), today()->endOfMonth()->toDateString()];
        $journal = new Journal($demo);
        $this->assertGreaterThan(400, count($journal->entries));
        foreach ($journal->entries as $e) {
            $this->assertSame(0, array_sum($e->lines), $e->text);
        }
        $reports = new Reports($demo, $from, $to);
        $find = fn (string $slug, string $label) => collect($reports->make($slug)['rows'])->last(fn ($r) => in_array($label, $r['cells'], true))['cells'];
        $worth = app(NetWorth::class)->current($demo);
        $this->assertEqualsWithDelta($worth['net_worth'], $find('posisi-keuangan', 'Jumlah ekuitas')[2], 0.05);
        $this->assertEqualsWithDelta($find('posisi-keuangan', 'Jumlah aset')[2], $find('posisi-keuangan', 'Jumlah liabilitas dan ekuitas')[2], 0.001);
        $this->assertEqualsWithDelta($find('posisi-keuangan', 'Jumlah aset')[3], $find('posisi-keuangan', 'Jumlah liabilitas dan ekuitas')[3], 0.001);
        $this->assertEqualsWithDelta($worth['net_worth'], $find('perubahan-ekuitas', 'Saldo akhir periode')[4], 0.05);
        $cash = app(Ledger::class)->accounts($demo, true)->where('type', '!=', 'credit')->sum('balance');
        $this->assertEqualsWithDelta($cash, $find('arus-kas', 'Kas dan setara kas akhir periode')[2], 0.001);
        $trial = $find('neraca-saldo', 'Jumlah');
        $this->assertEqualsWithDelta(0, $trial[2], 0.001);
        $this->assertEqualsWithDelta($trial[3], $trial[4], 0.001);
        $this->assertEqualsWithDelta($trial[5], $trial[6], 0.001);
        // Akun buatan sendiri (uang jaminan sewa) ikut kekayaan bersih, tetapi bukan aset tetap.
        $this->assertEqualsWithDelta($worth['assets'] - 1500000, $find('daftar-aset', 'Jumlah')[7], 0.001);
        $this->assertEqualsWithDelta($worth['debts'], $find('daftar-utang', 'Jumlah')[9], 0.001);
        $this->assertEqualsWithDelta($worth['receivables'], $find('daftar-piutang', 'Jumlah')[9], 0.001);
        $this->assertEqualsWithDelta($worth['investments'], $find('daftar-investasi', 'Jumlah')[7], 0.02);
        $spent = (float) $demo->transactions()->where('type', 'expense')->whereBetween('date', [$from, $to])->sum('amount');
        $this->assertEqualsWithDelta($spent, $find('laba-rugi', 'Jumlah beban rumah tangga')[2], 0.001);
        $this->assertEqualsWithDelta($spent, last($find('per-anggota', 'Jumlah')), 0.001);
        $this->assertEqualsWithDelta($spent, $find('realisasi-anggaran', 'Jumlah')[3], 0.001);
        // Periode tengah tahun: kas akhir harus sama dengan kas awal periode berikutnya.
        $mid = new Reports($demo, today()->startOfYear()->toDateString(), today()->startOfYear()->addMonths(5)->endOfMonth()->toDateString());
        $next = new Reports($demo, today()->startOfYear()->addMonths(6)->toDateString(), $to);
        $cell = fn (Reports $r, string $label) => collect($r->make('arus-kas')['rows'])->firstWhere('cells.1', $label)['cells'][2];
        $this->assertEqualsWithDelta($cell($mid, 'Kas dan setara kas akhir periode'), $cell($next, 'Kas dan setara kas awal periode'), 0.001);
    }

    public function test_category_groups_codes_and_default_person(): void
    {
        $kid = $this->home->categories()->where('name', 'Anak 2')->first();
        $this->post('/kategori', ['name' => 'Kursus piano', 'type' => 'expense', 'parent_id' => $kid->id, 'icon' => 'tag', 'beneficiary_id' => $kid->beneficiary_id])->assertSessionHasNoErrors();
        $new = $this->home->categories()->where('name', 'Kursus piano')->first();
        $this->assertSame('5-2315', $new->code);
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 150000, 'date' => '2026-06-10', 'account_id' => $this->account('A', 1000000), 'category_id' => $new->id])->assertSessionHasNoErrors();
        $this->assertSame('Anak 2', Transaction::first()->beneficiary->name);
        $this->put('/anggaran', ['month' => '2026-06', 'budget' => [$kid->id => 100000]]);
        $this->get('/anggaran?month=2026-06')->assertSee('Lewat Rp50.000');
        $this->get('/transaksi?month=2026-06&category='.$kid->id)->assertSee('Kursus piano');
        $this->delete("/kategori/{$kid->id}")->assertSessionHasErrors('delete');
        $codes = $this->home->categories()->pluck('code');
        $this->assertSame($codes->count(), $codes->unique()->count());
    }

    public function test_new_account_without_data_opens_every_page(): void
    {
        foreach (['/', '/transaksi', '/rekening', '/kategori', '/anggaran', '/aset', '/investasi', '/utang', '/target', '/rutin', '/laporan', '/laporan/excel'] as $url) {
            $this->get($url)->assertOk();
        }
        foreach (array_keys(Reports::LIST) as $slug) {
            $this->get("/laporan/$slug")->assertOk();
            $this->get("/laporan/$slug/excel")->assertOk();
        }
    }

    public function test_auth(): void
    {
        auth()->logout();
        $this->get('/')->assertRedirect('/masuk');
        config(['finance.allow_registration' => false]);
        $this->get('/daftar')->assertNotFound();
        config(['finance.admin' => ['name' => 'A', 'email' => 'a@example.com', 'password' => 'rahasia-sekali']]);
        $this->artisan('finance:admin')->assertExitCode(0);
        $this->artisan('finance:admin')->assertExitCode(0);
        $this->assertNotNull(UserProvider::findByEmail('a@example.com'));
        for ($i = 0; $i < 5; $i++) {
            $this->post('/masuk', ['email' => 'a@example.com', 'password' => 'salah'])->assertSessionHasErrors('email');
        }
        $this->post('/masuk', ['email' => 'a@example.com', 'password' => 'salah'])->assertStatus(429);
        $this->travel(2)->minutes();
        $this->post('/masuk', ['email' => 'a@example.com', 'password' => 'rahasia-sekali'])->assertRedirect('/');
    }

    public function test_balance_must_cover_every_outflow(): void
    {
        $a = $this->account('Dompet', 100000);
        $card = $this->account('Kartu', 0, 'credit');
        $food = $this->category('Makan & minum');
        $spend = ['type' => 'expense', 'date' => '2026-06-10', 'account_id' => $a, 'category_id' => $food];
        $this->post('/transaksi', $spend + ['amount' => 100001])->assertSessionHasErrors(['account_id' => 'Saldo Dompet tidak cukup. Sisa saldo Rp100.000, kurang Rp1.'])->assertSessionMissing('status');
        $this->assertSame(0, Transaction::count());
        // Biaya admin ikut dihitung.
        $this->post('/transaksi', ['type' => 'transfer', 'amount' => 100000, 'fee' => 500, 'date' => '2026-06-10', 'account_id' => $a, 'to_account_id' => $card])->assertSessionHasErrors('account_id');
        $this->post('/transaksi', $spend + ['amount' => 100000])->assertSessionHasNoErrors();
        $this->assertSame(0.0, $this->balance($a));
        // Kartu kredit boleh minus karena memang utang.
        $this->post('/transaksi', ['account_id' => $card, 'amount' => 50000] + $spend)->assertSessionHasNoErrors();

        // Mengubah: pengeluaran lama dikembalikan dulu, lalu diperiksa.
        $tx = Transaction::where('account_id', $a)->first();
        $this->put("/transaksi/{$tx->id}", $spend + ['amount' => 90000])->assertSessionHasNoErrors();
        $this->put("/transaksi/{$tx->id}", $spend + ['amount' => 100500])->assertSessionHasErrors('account_id');
        $this->assertEquals(90000, $tx->fresh()->amount);
        $this->assertMatchesRegularExpression('/data-spend="[^"]*&quot;'.$a.'&quot;:\[100000,false\]/', $this->get("/transaksi/{$tx->id}/edit")->getContent());

        // Menghapus pemasukan yang uangnya sudah dipakai juga ditolak.
        $this->post('/transaksi', ['type' => 'income', 'amount' => 20000, 'date' => '2026-06-11', 'account_id' => $a, 'category_id' => $this->category('Gaji')]);
        $this->post('/transaksi', $spend + ['amount' => 25000])->assertSessionHasNoErrors();
        $income = Transaction::where('type', 'income')->first();
        $this->delete("/transaksi/{$income->id}")->assertSessionHasErrors('account_id');
        $this->assertNotNull($income->fresh());

        // Aset, investasi, dan cicilan memakai aturan yang sama.
        $this->post('/aset', ['name' => 'X', 'type' => 'other', 'acquired_at' => '2026-06-01', 'cost' => 900000, 'method' => 'none', 'account_id' => $a])->assertSessionHasErrors('account_id');
        $this->post('/investasi', ['type' => 'gold', 'brand' => 'antam', 'unit_weight' => 1, 'pieces' => 1, 'date' => '2026-06-01', 'price' => 900000, 'account_id' => $a])->assertSessionHasErrors('account_id');
        $debt = $this->home->debts()->create(['direction' => 'payable', 'name' => 'D', 'type' => 'personal', 'start_date' => '2026-06-01', 'initial_balance' => 900000, 'balance' => 900000]);
        $this->post("/utang/{$debt->id}/bayar", ['date' => '2026-06-10', 'account_id' => $a, 'principal' => 6000, 'interest' => 0])->assertSessionHasErrors('account_id');
        $this->assertSame([0, 0, 0], [Asset::count(), Investment::count(), $debt->payments()->count()]);
        $this->assertSame(5000.0, $this->balance($a));
    }

    public function test_recurring_waits_until_balance_is_enough(): void
    {
        $a = $this->account('A', 1000);
        $this->post('/rutin', ['type' => 'expense', 'description' => 'Listrik', 'amount' => 5000, 'account_id' => $a, 'category_id' => $this->category('Tagihan & utilitas'), 'frequency' => 'monthly', 'start_date' => '2026-06-15'])->assertSessionHasNoErrors();
        $this->assertSame(0, Transaction::count());
        $this->get('/')->assertSee('1 transaksi rutin tertunda karena saldo kurang');
        $this->get('/rutin')->assertSee('karena saldo A kurang');
        $this->post('/transaksi', ['type' => 'income', 'amount' => 9000, 'date' => '2026-06-15', 'account_id' => $a, 'category_id' => $this->category('Gaji')]);
        $this->get('/')->assertDontSee('tertunda');
        $this->assertSame(5000.0, $this->balance($a));
    }

    public function test_husband_and_wife_share_one_book(): void
    {
        $a = $this->account('A', 1000000);
        $wife = UserFactory::join($this->user, 'manager', 'wife', 'istri@example.com', 'Istri Contoh');
        $this->actingAs($wife);
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 250000, 'date' => '2026-06-10', 'account_id' => $a, 'category_id' => $this->category('Belanja dapur'), 'description' => 'Pasar'])->assertSessionHasNoErrors();
        foreach (['/', '/transaksi', '/rekening', '/laporan', '/laporan/posisi-keuangan', '/anggaran', '/kategori', '/keluarga', '/profil', '/aktivitas'] as $page) {
            $this->get($page)->assertOk();
        }

        // Suami melihat catatan istri, siapa pencatatnya, dan bisa mengubahnya.
        $this->actingAs($this->user);
        $this->get('/transaksi')->assertSee('Pasar')->assertSee('dicatat Istri Contoh');
        $this->get('/transaksi?by='.$this->user->id)->assertDontSee('Pasar');
        $this->assertSame(750000.0, $this->balance($a));
        $tx = Transaction::first();
        $this->assertSame([$this->home->id, $wife->id], [$tx->household_id, $tx->created_by]);
        $this->get("/transaksi/{$tx->id}/edit")->assertOk();
    }

    public function test_family_profile_and_members(): void
    {
        $this->put('/keluarga', ['name' => 'Keluarga Contoh', 'city' => 'Bandung'])->assertSessionHasNoErrors();
        $child = $this->home->beneficiaries()->where('name', 'Anak 1')->first();
        $this->post('/anggota', ['name' => 'Bintang', 'relation' => 'child', 'birth_date' => '2018-06-16', 'beneficiary_id' => $child->id, 'rename' => 1])->assertSessionHasNoErrors();
        $this->get('/keluarga')->assertSee('Keluarga Contoh')->assertSee('Bintang')->assertSee('7 tahun');
        $this->assertSame('Bintang', $child->fresh()->name);
        $this->post('/anggota', ['name' => 'Istri', 'relation' => 'child', 'beneficiary_id' => $child->id, 'rename' => 1])->assertSessionHasErrors('rename');
        $id = $this->home->members()->value('id');
        $this->get("/anggota/$id/edit")->assertOk();
        $this->actingAs(UserFactory::owner());
        $this->get("/anggota/$id/edit")->assertNotFound();
        $this->get('/keluarga')->assertDontSee('Bintang');
    }

    public function test_outflows_are_shown_without_minus(): void
    {
        $a = $this->account('A', 5000000);
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 250000, 'date' => '2026-06-10', 'account_id' => $a, 'category_id' => $this->category('Belanja dapur')]);
        $this->post('/aset', ['name' => 'X', 'type' => 'other', 'acquired_at' => '2026-06-01', 'cost' => 400000, 'method' => 'none', 'account_id' => $a]);
        $this->post('/transaksi', ['type' => 'income', 'amount' => 300000, 'date' => '2026-06-10', 'account_id' => $a, 'category_id' => $this->category('Gaji')]);
        $this->get('/transaksi')->assertSee('Rp250.000')->assertDontSee('-Rp250.000')->assertDontSee('-Rp400.000');
        $rows = collect((new Reports($this->home, '2026-06-01', '2026-06-30'))->make('arus-kas')['rows'])->pluck('cells');
        $value = fn (string $label) => $rows->first(fn ($c) => $c[1] === $label)[2];
        $this->assertEquals(250000, $value('Belanja dapur'));
        $this->assertEquals(400000, $value('Pembelian aset tetap'));
        $this->assertEquals(-400000, $value('Kas bersih dari aktivitas investasi'));
        $this->assertEquals(4650000, $value('Kas dan setara kas akhir periode'));
    }

    private function bookBalances(): array
    {
        $j = new Journal($this->home->fresh());
        $b = $j->balances(null, '2026-06-15');
        $this->assertSame(0, array_sum($b));
        $net = -array_sum(array_filter($b, fn ($c) => ! in_array($j->coa->accounts[$c]->type, ['asset', 'liability']), ARRAY_FILTER_USE_KEY));
        $this->assertEqualsWithDelta($this->net(), $net / 100, 0.001);

        return $b;
    }

    public function test_paylater_difference_becomes_interest_expense(): void
    {
        $bank = $this->account('Bank', 5000000);
        $later = $this->account('SPayLater', 0, 'credit');
        $buy = function (float $amount) use ($later) {
            $this->post('/transaksi', ['date' => '2026-05-01', 'type' => 'expense', 'amount' => $amount, 'account_id' => $later, 'category_id' => $this->category('Belanja pribadi'), 'description' => 'Belanja'])->assertSessionHasNoErrors();

            return Transaction::where('type', 'expense')->latest('id')->value('id');
        };
        $url = "/rekening/$later/tagihan";
        $pay = fn (array $d) => $this->post($url, $d + ['account_id' => $bank, 'date' => '2026-06-01']);

        // Belanja 200.000, dibayar 212.000: selisih 12.000 menjadi beban bunga paylater.
        $a = $buy(200000);
        $pay(['transaction_id' => $a, 'paid' => 212000])->assertSessionHasNoErrors();
        $b = $this->bookBalances();
        $this->assertSame(1200000, $b['5-4200']);
        $this->assertSame(0.0, $this->balance($later));
        $this->assertSame(4788000.0, $this->balance($bank));

        // Cicilan tiga kali: tiap bayar 105.000 berisi pokok 100.000 dan bunga 5.000.
        $c = $buy(300000);
        $pay(['transaction_id' => $c, 'paid' => 105000, 'principal' => 100000])->assertSessionHasNoErrors();
        $this->assertSame(-200000.0, $this->balance($later));
        $this->assertSame(1700000, $this->bookBalances()['5-4200']);
        $pay(['transaction_id' => $c, 'paid' => 300000, 'principal' => 250000])->assertSessionHasErrors('principal');
        $pay(['transaction_id' => $c, 'paid' => 90000, 'principal' => 100000])->assertSessionHasErrors('principal');
        $pay(['transaction_id' => $a, 'paid' => 1000])->assertSessionHasErrors('transaction_id');
        $pay(['transaction_id' => $c, 'paid' => 90000000])->assertSessionHasErrors('account_id');

        // Kurang bayar menyisakan tagihan; transfer biasa ikut melunasi; seluruh tagihan boleh dibayar sekaligus.
        $pay(['transaction_id' => $c, 'paid' => 50000])->assertSessionHasNoErrors();
        $this->post('/transaksi', ['date' => '2026-06-02', 'type' => 'transfer', 'amount' => 50000, 'account_id' => $bank, 'to_account_id' => $later])->assertSessionHasNoErrors();
        $this->get($url)->assertOk()->assertSee('Sisa Rp100.000')->assertSee('Lunas');
        $pay(['paid' => 103000])->assertSessionHasNoErrors();
        $this->assertSame(0.0, $this->balance($later));
        $this->assertSame(2000000, $this->bookBalances()['5-4200']);
        $rows = (new Reports($this->home, '2026-06-01', '2026-06-30'))->make('daftar-paylater')['rows'];
        $this->assertSame([500000.0, 500000.0, 20000.0, 520000.0, 0.0], array_slice(end($rows)['cells'], 2, 5));

        // Menghapus pembayaran mengembalikan tagihan, bunga, dan saldo bank.
        $last = CreditPayment::latest('id')->first();
        $this->delete("$url/{$last->id}")->assertSessionHasNoErrors();
        $this->assertSame(-100000.0, $this->balance($later));
        $this->assertSame(1700000, $this->bookBalances()['5-4200']);
        $this->get("/rekening/$bank/tagihan")->assertNotFound();
        $this->delete("/rekening/$later")->assertSessionHasErrors('delete');
    }

    public function test_chart_accounts_can_be_added_and_edited(): void
    {
        $bank = $this->account('Bank', 1000000);
        $this->get('/akun')->assertOk()->assertSee('Uang sekolah (SPP)')->assertSee('Modal awal');

        // Akun beban: kode sendiri, kode otomatis, pindah kelompok, dan kode yang ditolak.
        $base = ['type' => 'expense', 'icon' => 'tag'];
        $this->post('/kategori', $base + ['name' => 'Arisan', 'code' => '5-6000'])->assertRedirect('/akun');
        $arisan = $this->home->categories()->firstWhere('code', '5-6000');
        foreach (['4-6000', '5-60', '5-9000', '5-1000'] as $bad) {
            $this->put("/kategori/{$arisan->id}", ['name' => 'Arisan', 'icon' => 'tag', 'code' => $bad])->assertSessionHasErrors('code');
        }
        $this->put("/kategori/{$arisan->id}", ['name' => 'Arisan RT', 'icon' => 'tag', 'code' => '5-6100'])->assertSessionHasNoErrors();
        $child = $this->home->categories()->firstWhere('code', '5-1001');
        $this->put("/kategori/{$child->id}", ['name' => 'Beras', 'icon' => 'tag', 'code' => '5-1001', 'parent_id' => $this->category('Makan & minum')])->assertSessionHasNoErrors();
        $this->assertSame('5-1104', $child->fresh()->code);

        // Nama akun bawaan bisa diganti dan dikembalikan.
        $this->put('/akun/1-3100/nama', ['name' => 'Mobil dan motor'])->assertRedirect('/akun');
        $this->assertSame('Mobil dan motor', (new Journal($this->home))->coa->accounts['1-3100']->name);
        $this->put('/akun/1-3100/nama', ['name' => ''])->assertSessionHasNoErrors();
        $this->assertSame('Kendaraan', (new Journal($this->home))->coa->accounts['1-3100']->name);
        $this->get('/akun/9-9999/nama')->assertNotFound();

        // Akun aset, liabilitas, dan ekuitas buatan sendiri dengan saldo awal dan mutasi.
        $this->post('/akun/neraca', ['name' => 'Uang muka', 'place' => 's:Aset lancar', 'opening_balance' => 200000])->assertSessionHasNoErrors();
        $this->post('/akun/neraca', ['name' => 'Titipan', 'place' => 's:Liabilitas jangka pendek', 'opening_balance' => 50000])->assertSessionHasNoErrors();
        $this->post('/akun/neraca', ['name' => 'Prive', 'place' => 'p:3-1000', 'opening_balance' => 0])->assertSessionHasNoErrors();
        $this->post('/akun/neraca', ['name' => 'Salah', 'place' => 's:Aset lancar', 'code' => '1-1005', 'opening_balance' => 0])->assertSessionHasErrors('code');
        [$asset, $debt, $draw] = $this->home->ledgerAccounts()->orderBy('id')->get()->all();
        $this->assertSame(['1-1600', '2-1600', '3-1001'], [$asset->code, $debt->code, $draw->code]);
        $this->assertSame(1150000.0, $this->net());
        $move = fn ($a, $type, $amount) => $this->post("/akun/neraca/{$a->id}/mutasi", ['type' => $type, 'amount' => $amount, 'account_id' => $bank, 'date' => '2026-06-10']);
        $move($asset, 'capital_out', 300000)->assertSessionHasNoErrors();
        $move($debt, 'capital_in', 100000)->assertSessionHasNoErrors();
        $move($draw, 'capital_out', 80000)->assertSessionHasNoErrors();
        $move($asset, 'capital_out', 9000000)->assertSessionHasErrors('account_id');
        $this->assertSame([500000.0, 150000.0, -80000.0], [$asset->balance(), $debt->balance(), $draw->balance()]);
        $this->assertSame(1070000.0, $this->net());
        $b = $this->bookBalances();
        $this->assertSame([50000000, -15000000, 8000000], [$b['1-1600'], $b['2-1600'], $b['3-1001']]);
        $this->delete("/akun/neraca/{$asset->id}")->assertSessionHasErrors('delete');
        $this->delete("/akun/neraca/{$draw->id}/mutasi/{$asset->ledger()->first()->id}")->assertNotFound();
        $this->delete("/akun/neraca/{$asset->id}/mutasi/{$asset->ledger()->first()->id}")->assertSessionHasNoErrors();
        $this->delete("/akun/neraca/{$asset->id}")->assertSessionHasNoErrors();
        foreach (array_keys(Reports::LIST) as $slug) {
            $this->get("/laporan/$slug")->assertOk();
        }
        foreach (['/akun', '/akun/neraca/create', "/akun/neraca/{$debt->id}", "/akun/neraca/{$debt->id}/edit", '/akun/1-3100/nama', '/saldo-awal', '/transaksi'] as $page) {
            $this->get($page)->assertOk();
        }
    }

    public function test_paylater_purchase_can_be_paid_from_the_transaction(): void
    {
        $bank = $this->account('Bank', 1000000);
        $later = $this->account('SPayLater', 0, 'credit');
        $buy = fn (string $amount, string $name) => $this->post('/transaksi', ['date' => '2026-06-01', 'type' => 'expense', 'amount' => $amount, 'account_id' => $later, 'category_id' => $this->category('Belanja dapur'), 'description' => $name]);
        $buy(100000, 'Lama');
        $res = $buy(200000, 'Baru')->assertSessionHas('status', 'Dicatat sebagai tagihan SPayLater.');
        $tx = $this->home->transactions()->firstWhere('description', 'Baru');
        $url = "/rekening/$later/tagihan?belanja={$tx->id}";
        $res->assertSessionHas('pay', url($url).'#bayar');
        $this->get('/transaksi?month=2026-06')->assertOk()->assertSee('Belum dibayar Rp200.000')->assertSee("belanja={$tx->id}#bayar", false);
        $this->get("/transaksi/{$tx->id}/edit")->assertOk()->assertSee('Belum dibayar Rp200.000');
        $this->assertMatchesRegularExpression('/value="'.$tx->id.'"[^>]*selected/', $this->get($url)->assertOk()->getContent());
        $this->post("/rekening/$later/tagihan", ['transaction_id' => $tx->id, 'paid' => 210000, 'account_id' => $bank, 'date' => '2026-06-10'])->assertSessionHasNoErrors();
        $this->get('/transaksi?month=2026-06')->assertOk()->assertSee('Tagihan lunas')->assertSee('Belum dibayar Rp100.000')->assertDontSee('Belum dibayar Rp200.000');
        $this->assertSame([790000.0, -100000.0], [$this->balance($bank), $this->balance($later)]);
    }

    public function test_opening_balance_is_editable_from_the_chart_and_accounts_can_be_removed(): void
    {
        $bank = $this->account('Bank A', 500000);
        $later = $this->account('Paylater', -100000, 'credit');
        $this->get('/akun/1-1100/nama')->assertOk()->assertSee('Bank A')->assertSee("accounts[$bank]", false);
        $this->put('/akun/1-1100/nama', ['name' => 'Rekening bank', 'accounts' => [$bank => 750000]])->assertSessionHasNoErrors();
        $this->put('/akun/2-1000/nama', ['name' => '', 'accounts' => [$later => 120000]])->assertSessionHasNoErrors();
        $this->assertSame([750000.0, -120000.0], [$this->balance($bank), $this->balance($later)]);
        // Isian rekening paylater memakai angka tagihan yang positif.
        $this->get("/rekening/$later/edit")->assertOk()->assertSee('120000.00', false)->assertDontSee('-120000.00', false);
        $this->put("/rekening/$later", ['name' => 'Paylater', 'type' => 'credit', 'opening_balance' => 90000])->assertSessionHasNoErrors();
        $this->assertSame(-90000.0, $this->balance($later));
        // Kelompok tanpa rekening: saldo awal membuat rekening pertama.
        $this->put('/akun/1-1300/nama', ['name' => '', 'new' => 300000])->assertSessionHasNoErrors();
        $this->assertSame('300000.00', $this->home->accounts()->where('type', 'savings')->sole()->opening_balance);
        foreach (['1-1000', '1-1500', '1-2100', '1-3100', '1-3900', '2-1300', '2-1000', '3-1000', '3-3100', '4-9000', '5-9000'] as $code) {
            $this->get("/akun/$code/nama")->assertOk();
        }

        // Akun bawaan yang belum dipakai bisa dihapus, dikembalikan, dan muncul lagi bila dipakai.
        $this->delete('/akun/1-1100/nama')->assertSessionHasErrors('delete');
        $this->delete('/akun/3-1000/nama')->assertSessionHasErrors('delete');
        $this->delete('/akun/1-2500/nama')->assertRedirect('/akun');
        $shown = fn (string $code) => isset((new Journal($this->home->fresh()))->visible()[$code]);
        $this->assertFalse($shown('1-2500'));
        $this->get('/akun')->assertOk()->assertSee('Akun bawaan yang dihapus (1)');
        $this->get('/laporan/bagan-akun')->assertOk()->assertDontSee('1-2500');
        $this->post('/akun/1-2500/pulihkan')->assertSessionHasNoErrors();
        $this->assertTrue($shown('1-2500'));
        $this->delete('/akun/1-1500/nama')->assertSessionHasNoErrors();
        $this->post('/utang', ['name' => 'Teman', 'direction' => 'receivable', 'type' => 'personal', 'purpose' => 'consumptive', 'initial_balance' => 50000, 'apr' => 0, 'minimum_payment' => 0, 'start_date' => '2026-01-01'])->assertSessionHasNoErrors();
        $this->assertTrue($shown('1-1500'));

        // Rekening yang dipakai tidak bisa dihapus; akun beban yang dipakai bisa setelah transaksinya dipindah.
        $from = $this->home->categories()->where('name', 'Uang sekolah (SPP)')->value('id');
        $to = $this->category('Belanja dapur');
        $this->post('/transaksi', ['date' => '2026-03-05', 'type' => 'expense', 'amount' => 40000, 'account_id' => $bank, 'category_id' => $from])->assertSessionHasNoErrors();
        $this->delete("/rekening/$bank")->assertSessionHasErrors('delete');
        $this->delete("/kategori/$from")->assertSessionHasErrors('delete');
        $this->get("/kategori/$from/edit")->assertOk()->assertSee('Pindahkan lalu hapus');
        $this->delete("/kategori/$from", ['move_to' => $this->category('Gaji')])->assertSessionHasErrors('move_to');
        $this->delete("/kategori/$from", ['move_to' => $to])->assertSessionHasNoErrors();
        $this->assertNull($this->home->categories()->find($from));
        $this->assertSame($to, $this->home->transactions()->sole()->category_id);
    }

    public function test_opening_balances_are_entered_in_one_form(): void
    {
        $bank = $this->account('Bank');
        $later = $this->account('SPayLater', 0, 'credit');
        $own = $this->home->ledgerAccounts()->create(['code' => '1-1600', 'name' => 'Uang muka', 'type' => 'asset', 'section' => 'Aset lancar']);
        $this->post('/transaksi', ['date' => '2026-03-05', 'type' => 'income', 'amount' => 100000, 'account_id' => $bank, 'category_id' => $this->category('Gaji')])->assertSessionHasNoErrors();
        $data = ['accounts' => [$bank => 900000, $later => 250000], 'ledger' => [$own->id => 400000]];
        $this->put('/saldo-awal', ['date' => '2026-04-01'] + $data)->assertSessionHasErrors('date');
        $this->put('/saldo-awal', ['date' => '2026-01-01'] + $data)->assertSessionHasNoErrors();
        $this->assertSame([1000000.0, -250000.0], [$this->balance($bank), $this->balance($later)]);
        $this->assertSame(1150000.0, $this->net());
        $this->assertSame(-105000000, $this->bookBalances()['3-1000']);
        $this->assertSame('2026-01-01', (new Journal($this->home->fresh()))->entries[0]->date);
        // Tagihan awal paylater bisa dibayar, bunganya ikut terpisah.
        $this->post("/rekening/$later/tagihan", ['paid' => 260000, 'account_id' => $bank, 'date' => '2026-06-01'])->assertSessionHasNoErrors();
        $this->assertSame(0.0, $this->balance($later));
        // Pasangan melihat dan mengubah saldo awal yang sama, orang lain tidak.
        $this->actingAs(UserFactory::owner())->put('/saldo-awal', ['date' => '2026-01-01', 'accounts' => [$bank => 5]])->assertSessionHasNoErrors();
        $this->assertSame('900000.00', Tenant::as($this->user->id, fn () => Account::find($bank)->opening_balance));
    }

    public function test_every_report_prints_to_pdf(): void
    {
        $a = $this->account('A', 5000000);
        $this->post('/transaksi', ['type' => 'expense', 'amount' => 250000, 'date' => '2026-06-10', 'account_id' => $a, 'category_id' => $this->category('Belanja dapur')]);
        foreach (array_keys(Reports::LIST) as $slug) {
            $this->get("/laporan/$slug/cetak")->assertOk()->assertSee('Pengaturan halaman');
            $this->assertStringStartsWith('%PDF-', $this->get("/laporan/$slug/pdf")->assertOk()->assertHeader('Content-Type', 'application/pdf')->getContent());
        }
        $box = function (array $o) {
            preg_match('/MediaBox \[0 0 ([\d.]+) ([\d.]+)\]/', $this->get('/laporan/laba-rugi/pdf?'.http_build_query($o))->assertOk()->getContent(), $m);

            return [round($m[1] / 72 * 25.4), round($m[2] / 72 * 25.4)];
        };
        $this->assertSame([210.0, 297.0], $box([]));
        $this->assertSame([330.0, 215.0], $box(['paper' => 'f4', 'orientation' => 'landscape', 'top' => 0, 'left' => 40, 'sign' => 1]));
        foreach (array_keys(Pdf::FONT) as $font) {
            $box(['font' => $font, 'size' => 12]);
        }
        $this->getJson('/laporan/laba-rugi/pdf?paper=a3')->assertUnprocessable();
        $this->getJson('/laporan/laba-rugi/pdf?left=90')->assertUnprocessable();
    }

    public function test_analysis_reads_the_books(): void
    {
        $home = $this->home;
        $account = $this->account('Rekening A', 10000000);
        $card = $this->account('Paylater', 0, 'credit');
        $start = today()->startOfMonth()->subMonths(2);
        $home->update(['opening_date' => $start]);
        $income = $home->categories()->where('code', '4-1000')->value('id');
        $expense = $home->categories()->where('code', '5-1000')->value('id');
        $ledger = app(Ledger::class);
        for ($i = 0; $i < 3; $i++) {
            $date = $start->copy()->addMonths($i)->toDateString();
            $ledger->save($home, ['type' => 'income', 'date' => $date, 'account_id' => $account, 'category_id' => $income, 'amount' => 5000000]);
            $ledger->save($home, ['type' => 'expense', 'date' => $date, 'account_id' => $i === 2 ? $card : $account, 'category_id' => $expense, 'amount' => 4500000]);
        }
        $a = Analysis::months($home, 12);
        // Aset 16 juta, utang 4,5 juta. Modal awal 10 juta dan akhir 11,5 juta, surplus 1,5 juta.
        $this->assertSame([14.0, 39.1, null], array_map(fn ($k) => $a->get($k)->value, ['roe', 'der', 'roi']));
        // Dua bulan lengkap: April dan Mei. Belanja paylater bulan ini adalah tagihan berjalan, bukan cicilan.
        $c = new Consultant($home, new Journal($home));
        $this->assertSame([2, 90.0, 10.0, 28.125], [$c->now->f['months'], $c->ratios['spending']['value'], $c->ratios['saving']['value'], $c->ratios['leverage']['value']]);
        $this->assertSame(['watch', 'watch', 'watch', 'good'], array_map(fn ($k) => $c->ratios[$k]['status'], ['spending', 'saving', 'reserve', 'leverage']));
        $this->assertStringContainsString('Lunasi Paylater', implode('|', array_column($c->advisor->items, 'title')));
        $this->get('/analisa?bulan=3')->assertOk()->assertSee('ROE, imbal hasil modal')->assertSee('Penuhi dana darurat')->assertSee('bukan pengganti nasihat perencana keuangan profesional');
        $this->get('/analisa?bulan=7')->assertSessionHasErrors('bulan');
        $this->get('/')->assertOk()->assertSee('Total kekayaan')->assertSee(money(16000000))->assertSee(money(11500000));
    }

    public function test_irregular_income_and_transfers_stay_out_of_the_averages(): void
    {
        $a = $this->account('A', 1000000);
        $b = $this->account('B');
        $this->home->update(['opening_date' => '2026-01-01']);
        $by = fn (string $code) => $this->home->categories()->where('code', $code)->value('id');
        $ledger = app(Ledger::class);
        foreach (['2026-03-01', '2026-04-01', '2026-05-01'] as $date) {
            $ledger->save($this->home, ['type' => 'income', 'date' => $date, 'account_id' => $a, 'category_id' => $by('4-1000'), 'amount' => 9000000]);
            $ledger->save($this->home, ['type' => 'transfer', 'date' => $date, 'account_id' => $a, 'to_account_id' => $b, 'amount' => 2000000]);
            $ledger->save($this->home, ['type' => 'expense', 'date' => $date, 'account_id' => $a, 'category_id' => $by('5-1000'), 'amount' => 3000000]);
        }
        $ledger->save($this->home, ['type' => 'income', 'date' => '2026-05-10', 'account_id' => $a, 'category_id' => $by('4-1004'), 'amount' => 9000000]);
        $f = (new Consultant($this->home, new Journal($this->home)))->now->f;
        $this->assertSame([3, 9000000.0, 3000000.0, 3000000.0], [$f['months'], $f['income'], $f['irregular'], $f['spend']['needs']]);
        $cut = $this->postJson('/analisa/simulasi', ['spend' => -5000000, 'class' => 'needs'])->assertOk()->json();
        $this->assertSame(['from' => money(6000000), 'to' => money(9000000), 'tone' => 'good'], $cut['surplus']);
        $this->assertStringContainsString('paling banyak '.money(3000000), $cut['notes'][0]);
    }

    public function test_analysis_form_plan_and_simulation(): void
    {
        $this->get('/analisa')->assertOk()->assertSee('Belum bisa dinilai')->assertDontSee('NaN');
        $this->get('/analisa/data')->assertOk()->assertSee('Tulis 0 bila belum punya');
        $this->put('/analisa/data', ['birth_date' => '1990-02-01', 'marital' => 'married', 'dependants' => '0', 'income_type' => 'variable', 'life_cover' => '', 'no_debt' => '1', 'inflation' => '4.5'])->assertRedirect('/analisa');
        $p = (new Consultant($this->home, new Journal($this->home)))->now;
        $this->assertSame([36, 0, null, 4.5, 12], [$p->f['profile']['age'], $p->f['profile']['dependants'], $p->f['profile']['life_cover'], (float) $p->f['profile']['assumptions']['inflation'], $p->sum['target']]);
        $this->put('/analisa/data', ['marital' => 'x', 'inflation' => 90])->assertSessionHasErrors(['marital', 'inflation']);

        $this->postJson('/analisa/rencana', ['key' => '30:data', 'done' => true])->assertNoContent();
        $this->assertDatabaseHas('plan_checks', ['household_id' => $this->home->id, 'key' => '30:data']);
        $this->get('/analisa')->assertSee('1 dari');
        $this->travel(31)->days();
        $this->get('/analisa')->assertDontSee('1 dari ');
        $this->postJson('/analisa/rencana', ['key' => '30:data', 'done' => false])->assertNoContent();
        $this->assertDatabaseCount('plan_checks', 0);
        $this->postJson('/analisa/rencana', ['key' => 'x', 'done' => true])->assertUnprocessable();
        $this->postJson('/analisa/simulasi', ['saving' => 500000])->assertOk()->assertJsonStructure(['rows', 'score' => ['from', 'to'], 'surplus', 'notes']);
        $this->postJson('/analisa/simulasi', ['kind' => 'x'])->assertUnprocessable();
    }

    public function test_ai_explanation_falls_back_and_sends_no_names(): void
    {
        $this->get('/analisa')->assertOk()->assertDontSee('Minta penjelasan AI');
        $this->postJson('/analisa/penjelasan')->assertStatus(503);
        config(['analysis_ai.enabled' => true, 'analysis_ai.key' => 'uji']);
        $this->user->profile->update(['full_name' => 'Nama Rahasia']);
        $this->home->update(['name' => 'Keluarga Rahasia']);
        $this->account('Bank Rahasia', 5000000);
        $this->home->debts()->create(['direction' => 'payable', 'name' => 'Utang Rahasia', 'type' => 'online_loan', 'purpose' => 'consumptive', 'start_date' => '2026-05-01', 'initial_balance' => 3000000, 'balance' => 3000000, 'apr' => 90, 'minimum_payment' => 500000]);
        $fake = new class extends Narrator
        {
            public array $sent = [];

            public ?string $text = null;

            protected function ask(array $payload): array
            {
                $this->sent[] = $payload;
                if ($this->text === null) {
                    throw new \RuntimeException('putus');
                }

                return ['kesimpulan' => $this->text, 'penyebab' => 'Datanya masih sedikit.', 'langkah' => [], 'penutup' => 'Pelan-pelan saja.'];
            }
        };
        $this->app->instance(Narrator::class, $fake);
        $this->get('/analisa')->assertOk()->assertSee('Minta penjelasan AI');
        $this->postJson('/analisa/penjelasan')->assertStatus(503)->assertJsonPath('message', fn ($m) => str_contains($m, 'tetap berlaku'));
        $fake->text = 'Tabung Rp123.456.789 segera.';
        $this->postJson('/analisa/penjelasan')->assertStatus(503);
        $fake->text = 'Utang Anda '.money(3000000).'.';
        $this->postJson('/analisa/penjelasan')->assertOk()->assertJsonPath('kesimpulan', $fake->text);
        $this->postJson('/analisa/penjelasan')->assertOk();
        $this->assertCount(3, $fake->sent);
        $this->assertStringNotContainsString('Rahasia', json_encode($fake->sent));
        $this->get('/analisa')->assertSee('Datanya masih sedikit.', false);
    }

    public function test_account_colours_follow_the_provider(): void
    {
        $color = fn (string $name, string $type, ?string $institution = null) => Brands::of(new Account(compact('name', 'type', 'institution')));
        $this->assertSame('BCA', $color('BCA utama', 'bank')->mark);
        $this->assertSame('blu', $color('Tabungan', 'savings', 'blu by BCA Digital')->mark);
        $this->assertSame('SPL', $color('S pay later', 'credit')->mark);
        $this->assertSame('GPL', $color('GoPay Later', 'credit')->mark);
        $this->assertSame('DN', $color('Dana', 'ewallet')->mark);
        $this->assertNull($color('Dana darurat', 'savings')->mark);
        $this->assertNull($color('Dompet tunai', 'cash')->mark);
        // Nama yang lebih khusus menang atas nama bank yang ada di dalamnya.
        foreach (['BCA Syariah' => 'BCS', 'Paylater BCA' => 'BCA', 'e-money Mandiri' => 'eM', 'BRI Ceria' => 'CR', 'Bank Mandiri Taspen' => 'MTP'] as $name => $mark) {
            $this->assertSame($mark, $color("$name rumah", 'credit')->mark, $name);
        }
        foreach (Brands::LIST as $name => $brand) {
            $this->assertSame($brand[3], $color('Rekening', 'ewallet', $name)->mark, $name);
            $this->assertSame($brand[1], $color('Rekening', 'credit', "$name.")->color, $name);
        }
    }

    public function test_account_form_offers_providers_and_accepts_a_logo(): void
    {
        $this->get('/rekening/create')->assertOk()->assertSee('Paylater BCA')->assertSee('GoPay')->assertSee('Pasang logo');
        $png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
        $data = ['name' => 'Belanja', 'type' => 'credit', 'institution' => 'SPayLater', 'opening_balance' => 0, 'logo' => $png];
        $this->post('/rekening', $data)->assertSessionHasNoErrors();
        $account = Account::firstWhere('name', 'Belanja');
        $this->assertSame([$png, 'SPL'], [$account->logo, Brands::of($account)->mark]);
        $this->get('/rekening')->assertSee($png, false);
        foreach (['https://example.com/a.png', 'data:image/svg+xml;base64,PHN2Zy8+', 'data:image/png;base64,PHN2Zy8+', $png.'" onload="x'] as $bad) {
            $this->post('/rekening', ['name' => 'Lain', 'logo' => $bad] + $data)->assertSessionHasErrors('logo');
        }
        $this->post('/rekening', ['name' => 'Laci', 'type' => 'cash'] + $data)->assertSessionHasNoErrors();
        $this->assertSame([null, null], [Account::firstWhere('name', 'Laci')->logo, Account::firstWhere('name', 'Laci')->institution]);
    }
}
