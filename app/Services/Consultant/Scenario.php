<?php

namespace App\Services\Consultant;

/** Perubahan pada larik angka untuk memperkirakan dampak dan simulasi "bagaimana jika". Murni hitungan. */
class Scenario
{
    /** Kurangi pengeluaran per kategori: kode => rupiah per bulan. */
    public static function spend(array $f, array $save): array
    {
        foreach ($f['categories'] as $i => $c) {
            if (isset($save[$c['code']])) {
                $v = min($c['amount'], $save[$c['code']]);
                $f['categories'][$i]['amount'] -= $v;
                $f['spend'][$c['class']] -= $v;
            }
        }

        return $f;
    }

    public static function liquid(array $f, float $add): array
    {
        $f['assets']['liquid'] += $add;

        return $f;
    }

    /** Utang dengan kunci ini dianggap lunas. */
    public static function clear(array $f, array $keys): array
    {
        $f['debts'] = array_values(array_filter($f['debts'], fn ($d) => ! in_array($d['key'], $keys)));
        $f['profile']['no_debt'] = true;

        return $f;
    }

    public static function pay(array $f, string $key, float $amount): array
    {
        foreach ($f['debts'] as $i => $d) {
            if ($d['key'] === $key) {
                $f['debts'][$i]['balance'] = max(0, $d['balance'] - $amount);
            }
        }

        return $f;
    }

    /**
     * Bagaimana jika. $x: spend (perubahan pengeluaran per bulan, boleh minus), class (needs|lifestyle),
     * instalment (cicilan baru per bulan), tenor (bulan), kind (consumptive|mortgage), saving (tambahan tabungan per bulan selama setahun).
     */
    public static function whatIf(array $f, array $x, array $config): array
    {
        if ($f['spend'] !== null) {
            $class = $x['class'] ?? 'lifestyle';
            $f['spend'][$class] = max(0, $f['spend'][$class] + ($x['spend'] ?? 0));
        }
        if (($x['instalment'] ?? 0) > 0) {
            $kind = $x['kind'] ?? 'consumptive';
            $apr = $config['debt']['simulation_apr'][$kind];
            $n = max(1, (int) ($x['tenor'] ?? 12));
            $rate = $apr / 1200;
            // Pokok pinjaman yang bisa dibiayai cicilan ini dengan bunga perkiraan.
            $balance = $x['instalment'] * (1 - (1 + $rate) ** -$n) / $rate;
            $f['debts'][] = ['key' => 'new', 'name' => 'Cicilan baru', 'type' => $kind === 'mortgage' ? 'mortgage' : 'other', 'purpose' => 'consumptive', 'apr' => $apr, 'balance' => $balance, 'pay' => $x['instalment'], 'left' => $n];
            if ($kind === 'mortgage') {
                $f['assets']['use'] += $balance;
            }
        }
        if (($x['saving'] ?? 0) > 0 && $f['spend'] !== null) {
            // Tabungan tambahan diambil dari gaya hidup, jadi tidak bisa melebihi pos itu.
            $v = min($x['saving'], $f['spend']['lifestyle']);
            $f['spend']['lifestyle'] -= $v;
            $f['assets']['liquid'] += $v * 12;
        }

        return $f;
    }
}
