<?php

namespace App\Services\Consultant;

/**
 * Rasio dan skor kesehatan keuangan. Murni hitungan: masukannya larik angka dari Figures (atau dari uji),
 * tanpa database dan tanpa tampilan. Semua uang dalam rupiah. null berarti "belum diisi", bukan nol.
 */
class Ratios
{
    /** @var array<string, array> */
    public array $items = [];

    /** @var array<string, mixed> */
    public array $sum;

    public array $score;

    public function __construct(public array $f, public array $config)
    {
        $this->sum = $this->totals();
        $this->build();
        $this->score = $this->scoring();
    }

    public static function part(?float $a, ?float $b): ?float
    {
        // Dibulatkan enam angka supaya nilai tepat di ambang batas tidak meleset karena pembulatan biner.
        return $a === null || $b === null || $b <= 0 ? null : round($a / $b * 100, 6);
    }

    public static function status(?float $value, array $rule): string
    {
        if ($value === null) {
            return 'none';
        }
        $ok = fn (float $limit) => $rule['better'] === 'low' ? $value <= $limit : $value >= $limit;

        return $ok($rule['good']) ? 'good' : ($ok($rule['watch']) ? 'watch' : 'bad');
    }

    private function totals(): array
    {
        $f = $this->f;
        $kinds = ['mortgage' => 0.0, 'productive' => 0.0, 'consumptive' => 0.0];
        $owed = 0.0;
        $due = $f['due_other'] ?? 0.0;
        foreach ($f['debts'] as $d) {
            $kinds[self::kind($d)] += $d['pay'];
            $owed += $d['balance'];
            $due += self::dueInYear($d);
        }
        $debt = $owed + ($f['debt_other'] ?? 0.0);
        $assets = array_sum($f['assets']);
        $spend = $f['spend'] === null ? null : array_sum($f['spend']);
        $instalment = array_sum($kinds);
        $outgo = $spend === null ? null : $spend + $instalment;
        $income = $f['income'] > 0 ? $f['income'] : null;
        $p = $f['profile'];

        return [
            'income' => $income, 'spend' => $spend, 'instalment' => $instalment, 'kinds' => $kinds, 'outgo' => $outgo,
            'surplus' => $income === null || $outgo === null ? null : $income - $outgo,
            'debt' => $debt, 'due' => $due, 'assets' => $assets, 'networth' => $assets - $debt, 'liquid' => $f['assets']['liquid'],
            'target' => $this->target($p), 'hasDebt' => $debt > 0, 'debtKnown' => $debt > 0 || ! empty($p['no_debt']),
            'retirement' => $this->retirement($outgo === null ? null : $spend),
            'lifeNeed' => $outgo === null ? null : $outgo * 12 * $this->config['life_years'] + $debt,
        ];
    }

    public static function kind(array $d): string
    {
        return $d['type'] === 'mortgage' ? 'mortgage' : ($d['purpose'] === 'productive' ? 'productive' : 'consumptive');
    }

    /** Pokok yang jatuh tempo dalam 12 bulan. */
    public static function dueInYear(array $d): float
    {
        if (! empty($d['card']) || (isset($d['left']) && $d['left'] <= 12)) {
            return $d['balance'];
        }
        $balance = $d['balance'];
        for ($i = 0; $i < 12 && $balance > 0; $i++) {
            $balance = max(0, $balance - max(0, $d['pay'] - $balance * Payoff::rate($d)));
        }

        return $d['balance'] - $balance;
    }

    /** Target dana darurat dalam bulan. */
    private function target(array $p): int
    {
        $r = $this->config['reserve'];
        $base = ($p['dependants'] ?? 0) > 0 ? $r['dependants'] : (($p['marital'] ?? null) === 'married' ? $r['married'] : $r['single']);

        return $base + (($p['income_type'] ?? null) === 'variable' ? $r['variable'] : 0);
    }

    /** Perkiraan dana dan kebutuhan pensiun, lengkap dengan asumsinya. */
    private function retirement(?float $spend): ?array
    {
        $p = $this->f['profile'];
        $a = array_merge($this->config['retirement'], array_filter($p['assumptions'] ?? [], fn ($v) => $v !== null));
        if (! isset($p['age'], $p['retire_age']) || $spend === null || $spend <= 0) {
            return null;
        }
        $years = max(0, $p['retire_age'] - $p['age']);
        $first = $spend * 12 * $a['spending_share'] / 100 * (1 + $a['inflation'] / 100) ** $years;
        $real = (1 + $a['return_after'] / 100) / (1 + $a['inflation'] / 100) - 1;
        $need = $first * (abs($real) < 1e-9 ? $a['years'] : (1 - (1 + $real) ** -$a['years']) / $real);
        $grow = (1 + $a['return_before'] / 100) ** $years;
        $rate = (1 + $a['return_before'] / 100) ** (1 / 12) - 1;
        $n = $years * 12;
        $annuity = $n === 0 ? 0 : ($rate > 0 ? ($grow - 1) / $rate : $n);
        $fund = $this->f['assets']['invest'] * $grow + max(0, $this->f['invest_new'] ?? 0) * $annuity;
        $gap = max(0, $need - $fund);

        return ['years' => $years, 'need' => $need, 'fund' => $fund, 'gap' => $gap, 'monthly' => $annuity > 0 ? $gap / $annuity : null, 'annuity' => $annuity, 'assumptions' => $a];
    }

    private function build(): void
    {
        $f = $this->f;
        $s = $this->sum;
        $p = $f['profile'];
        $income = $s['income'];
        $has = $income !== null && $s['spend'] !== null;
        $gap = fn (?float $v) => $v === null ? null : max(0.0, $v);
        $limit = fn (string $k) => $this->config['ratios'][$k]['good'] / 100;
        $noIncome = $s['spend'] !== null && $income === null ? 'income_missing' : null;

        $this->add('spending', $has ? self::part($s['outgo'], $income) : null, $s['outgo'], $income, $has ? $gap($s['outgo'] - $limit('spending') * $income) : null, $noIncome);
        $new = $f['invest_new'] ?? 0.0;
        $this->add('saving', $has ? round($s['surplus'] / $income * 100, 6) : null, $s['surplus'], $income, $has ? $gap($limit('saving') * $income - $s['surplus']) : null, $noIncome, ['x' => $has ? $s['surplus'] - $new : null, 'y' => $new]);
        foreach (['needs', 'lifestyle'] as $k) {
            $v = $s['spend'] === null ? null : $f['spend'][$k];
            $this->add($k, $has ? self::part($v, $income) : null, $v, $income, $has ? $gap($v - $limit($k) * $income) : null, $noIncome);
        }

        $rule = $this->config['ratios']['reserve'];
        $goal = $s['target'];
        $months = $s['outgo'] > 0 ? round($s['liquid'] / $s['outgo'], 6) : null;
        $this->add('reserve', $months, $s['liquid'], $s['outgo'], $months === null ? null : $gap($goal * $s['outgo'] - $s['liquid']), null, [], ['good' => $goal * $rule['good'] / 100, 'watch' => $goal * $rule['watch'] / 100] + $rule);
        $this->add('current', $s['due'] > 0 ? round($s['liquid'] / $s['due'], 6) : null, $s['liquid'], $s['due'], $s['due'] > 0 ? $gap($this->config['ratios']['current']['good'] * $s['due'] - $s['liquid']) : null, $s['due'] > 0 ? null : ($s['debtKnown'] ? 'na' : 'debt_unknown'));

        foreach (['instalment' => $s['instalment'], 'consumptive' => $s['kinds']['consumptive'], 'housing' => $s['kinds']['mortgage']] as $k => $v) {
            $why = ! $s['debtKnown'] ? 'debt_unknown' : ($k === 'housing' && ! array_filter($f['debts'], fn ($d) => $d['type'] === 'mortgage') ? 'na' : ($income === null ? 'income_missing' : null));
            $this->add($k, $why ? null : self::part($v, $income), $v, $income, $why ? null : $gap($v - $limit($k) * $income), $why);
        }
        $why = $s['debtKnown'] ? null : 'debt_unknown';
        // Utang tanpa aset sama sekali tidak bisa dibagi, tetapi jelas berada di atas batas bahaya.
        $all = $s['assets'] > 0 ? self::part($s['debt'], $s['assets']) : null;
        $this->add('leverage', $why ? null : $all, $s['debt'], $s['assets'], $why ? null : $gap($s['debt'] - $limit('leverage') * $s['assets']), $why, [], null, ! $why && $all === null && $s['hasDebt'] ? 'bad' : null);

        $known = $s['assets'] > 0 || $s['hasDebt'];
        $this->add('networth', $known ? $s['networth'] : null, $s['assets'], $s['debt'], null, null, ['month' => $f['networth_month'] ?? null, 'year' => $f['networth_year'] ?? null], null, $known ? 'info' : null);
        $why = $s['networth'] <= 0 ? ($known ? 'na' : null) : ($f['assets']['invest'] <= 0 && empty($p['no_invest']) ? 'none' : null);
        $this->add('invest', $why || ! $known ? null : self::part($f['assets']['invest'], $s['networth']), $f['assets']['invest'], $s['networth'], $why || ! $known ? null : $gap($limit('invest') * $s['networth'] - $f['assets']['invest']), $why);
        $free = $s['outgo'] > 0 ? self::part($f['passive'] ?? 0, $s['outgo']) : null;
        $this->add('freedom', $free, $f['passive'] ?? 0, $s['outgo'], $free === null ? null : $gap($s['outgo'] - ($f['passive'] ?? 0)), null, [], null, $free === null ? null : 'info');
        $r = $s['retirement'];
        $this->add('retirement', $r ? self::part($r['fund'], $r['need']) : null, $r['fund'] ?? null, $r['need'] ?? null, $r['gap'] ?? null, null, ['monthly' => $r['monthly'] ?? null]);

        $premium = $f['spend']['premium'] ?? null;
        $unknown = ! $premium && ($p['health'] ?? null) === null && ($p['life_cover'] ?? null) === null;
        $this->add('premium', $unknown || ! $has ? null : self::part($premium, $income), $premium, $income, null, $unknown ? 'none' : $noIncome, [], null, $unknown || ! $has ? null : 'info');
        $why = ($p['dependants'] ?? null) === 0 ? 'na' : (($p['dependants'] ?? null) === null || ($p['life_cover'] ?? null) === null ? 'none' : null);
        $cover = $why || $s['lifeNeed'] === null ? null : self::part($p['life_cover'], $s['lifeNeed']);
        $this->add('life', $cover, $p['life_cover'] ?? null, $s['lifeNeed'], $cover === null ? null : $gap($s['lifeNeed'] - $p['life_cover']), $why, ['years' => $this->config['life_years']]);
    }

    /** $why: alasan nilai kosong. "na" berarti tidak berlaku, selain itu datanya belum ada. */
    private function add(string $key, ?float $value, ?float $a, ?float $b, ?float $gap, ?string $why = null, array $extra = [], ?array $rule = null, ?string $status = null): void
    {
        $rule ??= $this->config['ratios'][$key];
        $value = $value !== null && is_finite($value) ? $value : null;
        $status ??= $rule['better'] === null ? 'none' : self::status($value, $rule);
        $this->items[$key] = [
            'key' => $key, 'no' => $rule['no'], 'group' => $rule['group'], 'unit' => $rule['unit'], 'better' => $rule['better'], 'good' => $rule['good'], 'watch' => $rule['watch'], 'scored' => $rule['scored'],
            'value' => $value, 'status' => $value === null && $status === 'none' && $why === 'na' ? 'na' : $status, 'a' => $a, 'b' => $b, 'gap' => $gap, 'why' => $why, 'extra' => $extra,
        ];
    }

    private function scoring(): array
    {
        $groups = [];
        $points = $weight = 0;
        foreach ($this->config['groups'] as $key => $g) {
            $rows = array_filter($this->items, fn ($r) => $r['group'] === $key && $r['scored'] && isset($this->config['points'][$r['status']]));
            $value = $rows ? array_sum(array_map(fn ($r) => $this->config['points'][$r['status']], $rows)) / count($rows) : null;
            $groups[$key] = ['key' => $key, 'name' => $g['name'], 'weight' => $g['weight'], 'value' => $value, 'count' => count($rows)];
            if ($value !== null) {
                $points += $value * $g['weight'];
                $weight += $g['weight'];
            }
        }
        // Bobot kelompok yang kosong dibagikan ke kelompok lain menurut perbandingannya.
        foreach ($groups as $k => $g) {
            $groups[$k]['share'] = $g['value'] === null || ! $weight ? 0 : round($g['weight'] / $weight * 100, 1);
        }
        $value = $weight ? (int) round($points / $weight) : null;
        $level = $value === null ? null : current(array_filter($this->config['scores'], fn ($l) => $value >= $l['min']));

        return ['value' => $value, 'name' => $level['name'] ?? null, 'tone' => $level['tone'] ?? 'none', 'groups' => $groups];
    }

    /** Kelengkapan data: kunci => sudah ada atau belum. Butir yang tidak berlaku tidak dihitung. */
    public function completeness(): array
    {
        $f = $this->f;
        $p = $f['profile'];
        $filled = [
            'income' => $this->sum['income'] !== null, 'expense' => $this->sum['spend'] !== null, 'months' => $f['months'] >= $this->config['average_months'],
            'age' => isset($p['age']), 'marital' => isset($p['marital']), 'dependants' => isset($p['dependants']), 'income_type' => isset($p['income_type']), 'retire_age' => isset($p['retire_age']),
            'debts' => $this->sum['debtKnown'], 'invest' => $f['assets']['invest'] > 0 || ! empty($p['no_invest']), 'health' => isset($p['health']), 'goals' => (bool) $f['goals'],
        ];
        if ($f['debts']) {
            $filled['debt_detail'] = ! array_filter($f['debts'], fn ($d) => $d['pay'] <= 0);
        }
        if (($p['dependants'] ?? null) !== 0) {
            $filled['life'] = isset($p['life_cover']);
        }
        if (! empty($f['unclassified'])) {
            $filled['classes'] = false;
        }

        return ['percent' => (int) round(count(array_filter($filled)) / count($filled) * 100), 'missing' => array_keys(array_filter($filled, fn ($v) => ! $v))];
    }
}
