<?php

namespace Tests\Feature;

use App\Support\Tenant;
use Illuminate\Foundation\Testing\RefreshDatabaseState;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use Tests\TestCase;
use Tests\TwoFamilies;

/** Proses harian memakai akun database sendiri, jadi datanya benar-benar disimpan dan tabelnya dibuat ulang setelah uji. */
class WorkerTest extends TestCase
{
    use TwoFamilies;

    protected function setUp(): void
    {
        parent::setUp();
        $this->artisan('migrate:fresh', ['--database' => 'owner', '--force' => true])->assertSuccessful();
        $this->families();
    }

    protected function tearDown(): void
    {
        foreach (['pgsql', 'worker', 'owner'] as $c) {
            DB::disconnect($c);
        }
        RefreshDatabaseState::$migrated = false;
        parent::tearDown();
    }

    public function test_daily_jobs_work_per_family_and_closed_families_are_purged(): void
    {
        [$a, $b] = [$this->ids['A'], $this->ids['B']];
        foreach (['A', 'B'] as $f) {
            Tenant::as($this->people[$f]['owner']->id, function () use ($f) {
                DB::table('recurring_transactions')->where('id', $this->ids[$f]['recurring'])->update(['next_date' => today()->toDateString()]);
                DB::table('investments')->insert(['household_id' => $this->ids[$f]['household'], 'created_by' => Tenant::userId(), 'type' => 'stock', 'name' => "Saham $f", 'code' => 'CNTH', 'quantity' => 10, 'avg_cost' => 100, 'auto_price' => true, 'created_at' => now(), 'updated_at' => now()]);
            });
        }
        Http::fake(['query1.finance.yahoo.com/*' => Http::response(['chart' => ['result' => [['meta' => ['regularMarketPrice' => 4100, 'regularMarketTime' => time(), 'currency' => 'IDR']]]]]), '*' => Http::response([], 500)]);
        $this->artisan('finance:daily')->assertSuccessful();
        $this->artisan('finance:prices')->assertSuccessful();
        // Satu permintaan harga untuk dua keluarga, tanpa jumlah kepemilikan.
        Http::assertSentCount(collect(Http::recorded())->count());
        $this->assertSame(1, collect(Http::recorded())->filter(fn ($r) => str_contains($r[0]->url(), 'CNTH'))->count());
        foreach (['A', 'B'] as $f) {
            Tenant::act($this->people[$f]['owner']->id);
            $rows = DB::table('transactions')->where('source_type', 'recurring')->get();
            $this->assertSame([$this->ids[$f]['household']], $rows->pluck('household_id')->all());
            $this->assertSame(1, DB::table('net_worth_snapshots')->whereNull('private_to')->count());
            $this->assertSame(0, DB::table('net_worth_snapshots')->where('private_to', $this->people[$f]['manager']->id)->count(), 'Kekayaan pribadi pasangan terlihat');
            $this->assertEquals(4100, DB::table('investments')->where('name', "Saham $f")->value('current_price'));
            Tenant::act($this->people[$f]['manager']->id);
            $this->assertSame(1, DB::table('net_worth_snapshots')->where('private_to', $this->people[$f]['manager']->id)->count());
        }

        // Akun proses harian tanpa keluarga yang ditunjuk tidak membaca data apa pun, dan setelah ditunjuk hanya keluarga itu.
        $worker = DB::connection('worker');
        $this->assertSame(0, $worker->table('transactions')->count());
        $worker->select("SELECT set_config('app.household_id', ?, false)", [$a['household']]);
        $this->assertSame([$a['household']], $worker->table('transactions')->distinct()->pluck('household_id')->all());
        $this->assertSame(0, $worker->table('transactions')->where('household_id', $b['household'])->update(['amount' => 1]));
        $worker->select("SELECT set_config('app.household_id', '', false)");
        try {
            $worker->table('users')->count();
            $this->fail('Proses harian bisa membaca akun login');
        } catch (\Illuminate\Database\QueryException $e) {
            $this->assertSame('42501', $e->getCode());
        }

        // Masa tenggang: belum lewat tidak dihapus, sudah lewat dihapus, keluarga lain utuh.
        Tenant::act($this->people['A']['owner']->id);
        $before = Tenant::as($this->people['B']['owner']->id, fn () => DB::table('transactions')->count());
        DB::table('households')->where('id', $a['household'])->update(['delete_at' => now()->addDay()]);
        $this->artisan('finance:daily')->assertSuccessful();
        $this->assertSame(1, DB::table('households')->count());
        DB::table('households')->where('id', $a['household'])->update(['delete_at' => now()->subMinute()]);
        $this->artisan('finance:daily')->assertSuccessful();
        Tenant::act($this->people['A']['owner']->id);
        $this->assertSame([0, 0, 1], [DB::table('households')->count(), DB::table('transactions')->count(), DB::table('users')->count()]);
        $this->assertSame($before, Tenant::as($this->people['B']['owner']->id, fn () => DB::table('transactions')->count()));
    }
}
