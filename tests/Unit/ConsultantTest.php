<?php

namespace Tests\Unit;

use App\Services\Consultant\Advisor;
use App\Services\Consultant\Narrator;
use App\Services\Consultant\Payoff;
use App\Services\Consultant\Ratios;
use App\Services\Consultant\RejectedAnswer;
use App\Services\Consultant\Scenario;
use App\Services\Consultant\Words;
use PHPUnit\Framework\Attributes\DataProvider;
use Tests\TestCase;

/** Uji mesin hitung tanpa database: rumus, nilai tepat di ambang batas, kasus khusus, dan empat profil. */
class ConsultantTest extends TestCase
{
    private static function person(array $o = []): array
    {
        return $o + ['age' => 30, 'marital' => 'single', 'dependants' => 0, 'income_type' => 'fixed', 'retire_age' => 56, 'health' => 'bpjs', 'life_cover' => 0, 'no_debt' => false, 'no_invest' => false, 'assumptions' => []];
    }

    private static function debt(string $key, string $name, string $type, float $balance, float $apr, float $pay, array $o = []): array
    {
        return $o + ['key' => $key, 'name' => $name, 'type' => $type, 'purpose' => 'consumptive', 'apr' => $apr, 'balance' => $balance, 'pay' => $pay, 'left' => null];
    }

    /** Dasar: pemasukan 10 juta. Isi yang diuji saja yang diganti. */
    private static function facts(array $o = []): array
    {
        $o['spend'] = array_key_exists('spend', $o) && $o['spend'] === null ? null : ($o['spend'] ?? []) + ['needs' => 0.0, 'lifestyle' => 0.0, 'premium' => 0.0, 'social' => 0.0, 'other' => 0.0];
        $o['assets'] = ($o['assets'] ?? []) + ['liquid' => 0.0, 'invest' => 0.0, 'use' => 0.0, 'other' => 0.0];
        $o['profile'] = self::person($o['profile'] ?? []);
        $names = ['needs' => 'Belanja dapur', 'lifestyle' => 'Makan di luar', 'premium' => 'Premi', 'social' => 'Zakat', 'other' => 'Lainnya'];
        $o['categories'] ??= array_values(array_map(fn ($k) => ['code' => $k, 'name' => $names[$k], 'class' => $k, 'amount' => $o['spend'][$k]], array_keys(array_filter($o['spend'] ?? []))));

        return $o + ['months' => 3, 'income' => 10e6, 'routine' => 10e6, 'passive' => 0.0, 'irregular' => 0.0, 'invest_new' => 0.0, 'debts' => [], 'debt_other' => 0.0, 'due_other' => 0.0, 'networth_month' => null, 'networth_year' => null, 'unclassified' => false, 'goals' => []];
    }

    private static function ratios(array $o = []): Ratios
    {
        return new Ratios(self::facts($o), config('analysis'));
    }

    private static function advisor(array $o): Advisor
    {
        return new Advisor(self::ratios($o), config('analysis_text'), '2026-06-15');
    }

    public static function limits(): array
    {
        $spend = fn ($k) => fn ($v) => ['spend' => [$k => $v * 1e5]];
        $debt = fn ($type, $purpose = 'consumptive') => fn ($v) => ['spend' => ['needs' => 1e6], 'debts' => [self::debt('a', 'A', $type, 50e6, 0, $v * 1e5, ['purpose' => $purpose])]];

        // kunci, pembuat data dari nilai rasio, batas sehat, batas waspada, arah
        return [
            '1 pengeluaran' => ['spending', $spend('needs'), 80, 100, 'low'],
            '2 tabungan' => ['saving', fn ($v) => ['spend' => ['needs' => 10e6 - $v * 1e5]], 20, 10, 'high'],
            '3 kebutuhan pokok' => ['needs', $spend('needs'), 50, 65, 'low'],
            '4 gaya hidup' => ['lifestyle', $spend('lifestyle'), 30, 40, 'low'],
            '5 dana darurat lajang' => ['reserve', fn ($v) => ['spend' => ['needs' => 4e6], 'assets' => ['liquid' => $v * 4e6]], 6, 3, 'high'],
            '5 dana darurat menikah' => ['reserve', fn ($v) => ['spend' => ['needs' => 4e6], 'assets' => ['liquid' => $v * 4e6], 'profile' => ['marital' => 'married']], 9, 4.5, 'high'],
            '5 dana darurat tanggungan dan tidak tetap' => ['reserve', fn ($v) => ['spend' => ['needs' => 4e6], 'assets' => ['liquid' => $v * 4e6], 'profile' => ['dependants' => 1, 'income_type' => 'variable']], 15, 7.5, 'high'],
            '6 lancar' => ['current', fn ($v) => ['assets' => ['liquid' => $v * 12e6], 'debts' => [self::debt('a', 'A', 'other', 50e6, 0, 1e6)]], 1.5, 1, 'high'],
            '7 cicilan' => ['instalment', $debt('vehicle'), 30, 40, 'low'],
            '8 cicilan konsumtif' => ['consumptive', $debt('vehicle'), 10, 20, 'low'],
            '9 cicilan rumah' => ['housing', $debt('mortgage'), 28, 35, 'low'],
            '10 utang terhadap aset' => ['leverage', fn ($v) => ['assets' => ['use' => 100e6], 'debts' => [self::debt('a', 'A', 'mortgage', $v * 1e6, 5, 1e6)]], 35, 50, 'low'],
            '12 investasi' => ['invest', fn ($v) => ['assets' => ['invest' => $v * 1e6, 'use' => (100 - $v) * 1e6]], 50, 25, 'high'],
            // Tanpa inflasi dan imbal hasil, kebutuhan = 5 juta x 12 x 20 = 1,2 miliar.
            '14 pensiun' => ['retirement', fn ($v) => ['spend' => ['needs' => 5e6], 'assets' => ['invest' => $v * 12e6], 'profile' => ['assumptions' => ['inflation' => 0, 'return_before' => 0, 'return_after' => 0, 'years' => 20, 'spending_share' => 100]]], 100, 60, 'high'],
            '16 asuransi jiwa' => ['life', fn ($v) => ['spend' => ['needs' => 5e6], 'profile' => ['dependants' => 2, 'life_cover' => $v * 6e6]], 100, 50, 'high'],
        ];
    }

    #[DataProvider('limits')]
    public function test_each_ratio_at_its_exact_limits(string $key, callable $make, float $good, float $watch, string $better): void
    {
        $step = 0.01 * ($better === 'low' ? 1 : -1);
        foreach ([[$good, 'good'], [$good + $step, 'watch'], [$watch, 'watch'], [$watch + $step, 'bad']] as [$v, $status]) {
            $i = self::ratios($make($v))->items[$key];
            $this->assertEqualsWithDelta($v, $i['value'], 0.0001, $key);
            $this->assertSame($status, $i['status'], "$key pada $v");
            $status === 'good' ? $this->assertEqualsWithDelta(0, $i['gap'], 0.01) : $this->assertGreaterThan(0, $i['gap']);
        }
    }

    public function test_information_ratios_and_formulas(): void
    {
        $r = self::ratios(['income' => 20e6, 'passive' => 2e6, 'invest_new' => 1e6, 'spend' => ['needs' => 6e6, 'lifestyle' => 2e6, 'premium' => 1e6, 'social' => 5e5, 'other' => 5e5], 'assets' => ['liquid' => 30e6, 'invest' => 70e6, 'use' => 300e6],
            'debts' => [self::debt('k', 'KPR', 'mortgage', 100e6, 6, 3e6), self::debt('m', 'Modal usaha', 'business', 20e6, 0, 1e6, ['purpose' => 'productive']), self::debt('h', 'HP', 'other', 5e6, 0, 1e6)]]);
        $v = array_map(fn ($i) => $i['value'] === null ? null : round($i['value'], 2), $r->items);
        $this->assertSame([75.0, 25.0, 30.0, 10.0, 2.0], [$v['spending'], $v['saving'], $v['needs'], $v['lifestyle'], $v['reserve']]);
        $this->assertSame([25.0, 5.0, 15.0, 31.25], [$v['instalment'], $v['consumptive'], $v['housing'], $v['leverage']]);
        $this->assertSame([275e6, 25.45, 13.33, 5.0], [$v['networth'], $v['invest'], $v['freedom'], $v['premium']]);
        $this->assertSame(['info', 'info', 'info'], [$r->items['networth']['status'], $r->items['freedom']['status'], $r->items['premium']['status']]);
        // Jatuh tempo setahun: HP lunas 5 juta, usaha 12 juta, dan pokok KPR 12 bulan.
        $kpr = 100e6 - (100e6 * 1.005 ** 12 - 3e6 * (1.005 ** 12 - 1) / 0.005);
        $this->assertEqualsWithDelta(5e6 + 12e6 + $kpr, $r->sum['due'], 1);
        $w = (new Words(config('analysis_text')))->ratio($r->items['spending'], $r);
        $this->assertStringContainsString('Rp15.000.000', $w['formula']);
        $this->assertStringContainsString('Rp20.000.000', $w['formula']);
        $this->assertSame(['75%', 'Paling banyak 80%'], [$w['text'], $w['target']]);
        $this->assertSame('12,5%', Words::value(12.5, 'percent'));
    }

    public function test_retirement_projection_uses_the_assumptions(): void
    {
        $make = fn ($a) => self::ratios(['spend' => ['needs' => 5e6], 'invest_new' => 1e6, 'assets' => ['invest' => 100e6], 'profile' => ['age' => 46, 'retire_age' => 56, 'assumptions' => $a]])->sum['retirement'];
        $r = $make(['inflation' => 4, 'return_before' => 8, 'return_after' => 4, 'years' => 20, 'spending_share' => 80]);
        $this->assertEqualsWithDelta(5e6 * 12 * 0.8 * 1.04 ** 10 * 20, $r['need'], 1);
        $this->assertEqualsWithDelta(100e6 * 1.08 ** 10 + 1e6 * (1.08 ** 10 - 1) / (1.08 ** (1 / 12) - 1), $r['fund'], 1);
        $this->assertGreaterThan($r['need'], $make(['inflation' => 6, 'return_before' => 8, 'return_after' => 4, 'years' => 20, 'spending_share' => 80])['need']);
        $this->assertSame(3.5, (float) $make([])['assumptions']['inflation']);
    }

    /** Semua kalimat dan angka untuk satu keadaan harus bersih dari NaN dan Infinity. */
    private function clean(array $o): Ratios
    {
        $r = self::ratios($o);
        $a = new Advisor($r, config('analysis_text'), '2026-06-15');
        $words = new Words(config('analysis_text'));
        $rows = array_map(fn ($i) => $words->ratio($i, $r, $r), $r->items);
        $all = json_encode([$rows, $r->sum, $r->score, $a->items, $a->plan($r->completeness()['missing']), $a->summary([], []), new Ratios(Scenario::whatIf($r->f, ['spend' => -1e9, 'instalment' => 1e6, 'saving' => 1e9], config('analysis')), config('analysis'))], JSON_THROW_ON_ERROR);
        $this->assertDoesNotMatchRegularExpression('/\bNaN\b|\bINF\b|Infinity|\{[a-z]+\}/i', $all);
        $this->assertLessThanOrEqual($a->available + 0.01, array_sum(array_column($a->items, 'amount')));

        return $r;
    }

    public function test_special_cases(): void
    {
        // Pemasukan nol: tidak dibagi nol dan tidak dianggap sehat.
        $r = $this->clean(['income' => null, 'routine' => 0.0, 'spend' => ['needs' => 3e6], 'assets' => ['liquid' => 9e6]]);
        $this->assertSame([null, 'none', 3.0], [$r->items['spending']['value'], $r->items['spending']['status'], $r->items['reserve']['value']]);
        $this->assertSame('income', self::advisor(['income' => null, 'spend' => ['needs' => 3e6]])->items[0]['key']);

        // Tanpa utang: yang sudah dipastikan bernilai nol dan sehat, yang belum dikonfirmasi "belum diisi".
        $r = $this->clean(['spend' => ['needs' => 5e6], 'assets' => ['liquid' => 1e6], 'profile' => ['no_debt' => true]]);
        $this->assertSame(['good', 0.0, 'na', 'na'], [$r->items['instalment']['status'], $r->items['instalment']['value'], $r->items['housing']['status'], $r->items['current']['status']]);
        $r = $this->clean(['spend' => ['needs' => 5e6], 'assets' => ['liquid' => 1e6]]);
        $this->assertSame(['none', null], [$r->items['instalment']['status'], $r->items['instalment']['value']]);
        $this->assertNull($r->score['groups']['debt']['value']);

        // Aset nol.
        $this->assertSame('none', $this->clean([])->items['networth']['status']);
        $r = $this->clean(['spend' => ['needs' => 5e6], 'debts' => [self::debt('a', 'A', 'other', 5e6, 10, 5e5)]]);
        $this->assertSame([null, 'bad'], [$r->items['leverage']['value'], $r->items['leverage']['status']]);

        // Kekayaan bersih negatif: rasio investasi tidak berlaku.
        $this->assertSame([-4e6, 'na'], [$r->items['networth']['value'] + 1e6, $r->items['invest']['status']]);

        // Kurang dari 3 bulan dan belum ada catatan sama sekali.
        $r = $this->clean(['months' => 1, 'spend' => ['needs' => 5e6]]);
        $this->assertContains('months', $r->completeness()['missing']);
        $r = $this->clean(['months' => 0, 'income' => null, 'spend' => null, 'invest_new' => null, 'profile' => array_fill_keys(['age', 'marital', 'dependants', 'income_type', 'retire_age', 'health', 'life_cover'], null)]);
        $this->assertSame([null, null], [$r->score['value'], $r->score['name']]);
        $this->assertLessThan(10, $r->completeness()['percent']);

        // Asuransi jiwa hanya berlaku bila ada tanggungan, dan yang belum diisi bukan nol.
        $this->assertSame('na', self::ratios(['spend' => ['needs' => 1e6]])->items['life']['status']);
        $this->assertSame('none', self::ratios(['spend' => ['needs' => 1e6], 'profile' => ['dependants' => 1, 'life_cover' => null]])->items['life']['status']);
        $this->assertSame('bad', self::ratios(['spend' => ['needs' => 1e6], 'profile' => ['dependants' => 1, 'life_cover' => 0]])->items['life']['status']);
    }

    public function test_score_weights_and_redistribution(): void
    {
        // Arus kas: 100, 100, 100, 100. Likuiditas: 0. Utang tidak diketahui, kekayaan: investasi 50, pensiun belum diisi. Proteksi tidak berlaku.
        $r = self::ratios(['spend' => ['needs' => 4e6], 'assets' => ['liquid' => 4e6, 'invest' => 30e6, 'use' => 66e6], 'profile' => ['retire_age' => null]]);
        $this->assertSame([100, 0, null, 50, null], array_map(fn ($g) => $g['value'] === null ? null : (int) $g['value'], array_values($r->score['groups'])));
        $this->assertSame((int) round((100 * 25 + 0 * 25 + 50 * 15) / 65), $r->score['value']);
        $this->assertEqualsWithDelta(100, array_sum(array_column($r->score['groups'], 'share')), 0.2);
        $this->assertSame('Perlu Perbaikan', $r->score['name']);
        foreach ([[80, 'Sangat Sehat'], [79, 'Cukup Sehat'], [60, 'Cukup Sehat'], [59, 'Perlu Perbaikan'], [40, 'Perlu Perbaikan'], [39, 'Kritis'], [0, 'Kritis']] as [$v, $name]) {
            $this->assertSame($name, current(array_filter(config('analysis.scores'), fn ($l) => $v >= $l['min']))['name']);
        }
        $this->assertSame(100, array_sum(array_column(config('analysis.groups'), 'weight')));
    }

    public function test_four_profiles_get_different_and_sensible_priorities(): void
    {
        $goal = ['id' => 1, 'type' => 'saving', 'name' => 'Umrah', 'target' => 40e6, 'saved' => 10e6, 'months' => 24];
        $profiles = [
            'lajang bergaji tetap' => ['income' => 9e6, 'spend' => ['needs' => 3.5e6, 'lifestyle' => 2.2e6], 'assets' => ['liquid' => 12e6, 'invest' => 5e6], 'invest_new' => 5e5, 'profile' => ['age' => 26, 'no_debt' => true], 'goals' => [$goal]],
            'keluarga dengan KPR' => ['income' => 18e6, 'spend' => ['needs' => 7.5e6, 'lifestyle' => 1.5e6, 'premium' => 5e5], 'assets' => ['liquid' => 40e6, 'invest' => 30e6, 'use' => 600e6],
                'debts' => [self::debt('k', 'KPR', 'mortgage', 300e6, 9, 4e6)], 'profile' => ['age' => 38, 'marital' => 'married', 'dependants' => 2, 'life_cover' => 200e6]],
            'freelancer' => ['income' => 8e6, 'spend' => ['needs' => 4e6, 'lifestyle' => 1.8e6], 'assets' => ['liquid' => 3e6], 'profile' => ['income_type' => 'variable', 'no_debt' => true, 'health' => 'none', 'no_invest' => true]],
            'terjerat pinjol' => ['income' => 6e6, 'spend' => ['needs' => 3.8e6, 'lifestyle' => 1.2e6], 'assets' => ['liquid' => 4e5], 'debts' => [
                self::debt('p', 'Pinjol A', 'online_loan', 8e6, 100, 1.5e6, ['missed' => 1, 'late' => false, 'paid' => false, 'due_in' => 12]), self::debt('q', 'Paylater', 'paylater', 4e6, 36, 6e5)], 'profile' => ['no_invest' => true]],
        ];
        $keys = $scores = [];
        foreach ($profiles as $name => $f) {
            $this->clean($f);
            $a = self::advisor($f);
            $keys[$name] = array_column($a->items, 'key');
            $scores[$name] = self::ratios($f)->score;
            $steps = array_column($a->items, 'step');
            $sorted = $steps;
            sort($sorted);
            $this->assertSame($sorted, $steps, $name);
            foreach ($a->items as $i) {
                $this->assertTrue($i['title'] && $i['text'] && $i['reason'] && $i['money'] && $i['when'] && $i['difficulty'] && ($i['impact'] || $i['effect'] !== null || $i['amount'] <= 0), $name.' '.$i['key']);
            }
        }
        $this->assertSame(['reserve', 'goal', 'retirement'], $keys['lajang bergaji tetap']);
        $this->assertSame(['life', 'reserve', 'retirement', 'low-debt'], $keys['keluarga dengan KPR']);
        $this->assertSame(['starter', 'health'], array_slice($keys['freelancer'], 0, 2));
        $this->assertSame(['deficit', 'due-p', 'starter', 'high-debt'], array_slice($keys['terjerat pinjol'], 0, 4));
        $this->assertCount(4, array_unique(array_map(fn ($k) => implode(',', array_slice($k, 0, 3)), $keys)));
        $this->assertSame('Kritis', $scores['terjerat pinjol']['name']);
        $this->assertGreaterThan($scores['terjerat pinjol']['value'], $scores['keluarga dengan KPR']['value']);

        $pinjol = self::advisor($profiles['terjerat pinjol']);
        $this->assertTrue($pinjol->critical);
        $this->assertStringContainsString('Makan di luar dari Rp1.200.000 menjadi Rp840.000', $pinjol->items[0]['text']);
        $this->assertStringContainsString('Pinjol A', $pinjol->items[3]['title']);
        $this->assertStringContainsString('perencana keuangan bersertifikat', $pinjol->summary([], []));
        $this->assertSame(9, self::ratios($profiles['freelancer'])->sum['target']);
    }

    public function test_payoff_strategies(): void
    {
        $debts = [self::debt('a', 'Mahal', 'online_loan', 10e6, 60, 6e5), self::debt('b', 'Kecil', 'other', 2e6, 6, 2e5)];
        $fast = Payoff::simulate($debts, 'avalanche', 1e6);
        $ball = Payoff::simulate($debts, 'snowball', 1e6);
        $min = Payoff::simulate($debts, 'minimum');
        $this->assertLessThan($ball['interest'], $fast['interest']);
        $this->assertLessThan($min['interest'], $ball['interest']);
        $this->assertSame('Kecil', array_key_first($ball['order']));
        $this->assertSame(['months' => 5, 'interest' => 0.0, 'order' => ['Nol' => 5]], Payoff::simulate([self::debt('n', 'Nol', 'other', 5e6, 0, 1e6)], 'minimum'));
        $this->assertNull(Payoff::simulate([self::debt('n', 'Macet', 'online_loan', 5e6, 100, 1e5)], 'minimum')['months']);
    }

    public function test_ai_answers_may_only_use_calculated_numbers(): void
    {
        $n = new Narrator;
        $data = ['skor' => 69, 'rasio' => [['nilai' => '64,7%', 'batas' => 'Paling banyak 80%']], 'prioritas' => [['nomor' => 1, 'nominal' => 'Rp340.000 per bulan']]];
        $say = fn (string $t, array $steps = []) => ['kesimpulan' => $t, 'penyebab' => '', 'langkah' => $steps, 'penutup' => 'Tetap semangat.'];
        $ok = $n->check($say('Skor Anda 69 dan pengeluaran 64,7%.', [['nomor' => 1, 'penjelasan' => 'Mulai Rp340.000 sekarang.'], ['nomor' => 9, 'penjelasan' => 'Dibuang.']]), $data);
        $this->assertSame([1 => 'Mulai Rp340.000 sekarang.'], $ok['langkah']);
        foreach (['Sisihkan Rp500.000.', 'Pengeluaran 65%.', 'Sisihkan dua juta.', 'Pengeluaran 64,7.', 'Hasilnya dijamin naik.', ''] as $bad) {
            try {
                $n->check($say($bad), $data);
                $this->fail('Seharusnya ditolak: '.$bad);
            } catch (RejectedAnswer) {
                $this->addToAssertionCount(1);
            }
        }
    }
}
