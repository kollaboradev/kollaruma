<?php

namespace App\Services\Consultant;

/** Simulasi pelunasan utang dengan bunga tetap. Murni hitungan. */
class Payoff
{
    public const MAX_MONTHS = 600;

    /** Bunga per bulan. Kartu kredit dan paylater berbunga harian, pinjaman lain bulanan. */
    public static function rate(array $d): float
    {
        $apr = $d['apr'] / 100;

        return in_array($d['type'], ['credit_card', 'paylater']) ? (1 + $apr / 365) ** (365 / 12) - 1 : $apr / 12;
    }

    /**
     * $strategy: minimum | snowball | avalanche. Pada dua yang terakhir, cicilan utang yang lunas dialihkan ke utang berikutnya.
     *
     * @param  array<int, array{name:string, type:string, balance:float, apr:float, pay:float}>  $debts
     * @return array{months:?int, interest:float, order:array<string,int>}
     */
    public static function simulate(array $debts, string $strategy, float $extra = 0): array
    {
        $items = [];
        foreach ($debts as $d) {
            if ($d['balance'] > 0) {
                $items[] = ['name' => $d['name'], 'balance' => (float) $d['balance'], 'rate' => self::rate($d), 'min' => (float) $d['pay']];
            }
        }
        usort($items, fn ($a, $b) => $strategy === 'avalanche'
            ? [$b['rate'], $a['balance']] <=> [$a['rate'], $b['balance']]
            : [$a['balance'], $b['rate']] <=> [$b['balance'], $a['rate']]);

        $budget = array_sum(array_column($items, 'min')) + $extra;
        $interest = 0.0;
        $order = [];
        $month = 0;
        while ($items && $month < self::MAX_MONTHS) {
            $month++;
            $pool = $strategy === 'minimum' ? 0 : $budget;
            foreach ($items as &$i) {
                $charge = $i['balance'] * $i['rate'];
                $interest += $charge;
                $i['balance'] += $charge;
                $pay = min($i['min'], $i['balance']);
                $i['balance'] -= $pay;
                $pool -= $pay;
            }
            unset($i);
            foreach ($items as &$i) {
                if ($pool <= 0) {
                    break;
                }
                $pay = min($pool, $i['balance']);
                $i['balance'] -= $pay;
                $pool -= $pay;
            }
            unset($i);
            foreach ($items as $k => $i) {
                if ($i['balance'] < 0.01) {
                    $order[$i['name']] = $month;
                    unset($items[$k]);
                }
            }
        }

        return ['months' => $items ? null : $month, 'interest' => round($interest, 2), 'order' => $order];
    }
}
