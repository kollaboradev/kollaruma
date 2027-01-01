<?php

namespace App\Services\Consultant;

/** Mengubah hasil Ratios menjadi kalimat. Semua angkanya berasal dari hitungan, kalimatnya dari config/analysis_text.php. */
class Words
{
    private const MONTHS = ['Januari', 'Februari', 'Maret', 'April', 'Mei', 'Juni', 'Juli', 'Agustus', 'September', 'Oktober', 'November', 'Desember'];

    public function __construct(private array $text) {}

    public static function fill(string $t, array $v): string
    {
        return strtr($t, array_combine(array_map(fn ($k) => '{'.$k.'}', array_keys($v)), array_map('strval', $v)));
    }

    public static function value(?float $v, string $unit): string
    {
        return $v === null ? '-' : ($unit === 'money' ? money($v) : qty($v, 1).['percent' => '%', 'months' => ' bulan', 'times' => ' kali'][$unit]);
    }

    public static function target(array $i): string
    {
        return match (true) {
            $i['key'] === 'premium' => 'Acuan '.qty($i['watch']).' sampai '.qty($i['good']).'%',
            $i['key'] === 'freedom' => 'Menuju '.qty($i['good']).'%',
            $i['better'] === null => 'Terus bertambah',
            default => ($i['better'] === 'low' ? 'Paling banyak ' : 'Minimal ').self::value($i['good'], $i['unit']),
        };
    }

    /** Akhir bulan ke-$n dari hari ini, misalnya "31 Maret 2027". */
    public static function date(string $today, int $n): string
    {
        [$y, $m] = array_map('intval', explode('-', $today));
        $k = $y * 12 + $m - 1 + $n;
        [$y, $m] = [intdiv($k, 12), $k % 12 + 1];

        return date('t', mktime(0, 0, 0, $m, 1, $y)).' '.self::MONTHS[$m - 1].' '.$y;
    }

    public static function duration(int $n): string
    {
        return implode(' ', array_filter([$n >= 12 ? intdiv($n, 12).' tahun' : '', $n % 12 || $n < 12 ? ($n % 12).' bulan' : '']));
    }

    /** Rasio lengkap dengan rumus, arti, penyebab, tren, selisih, dan tindakan. */
    public function ratio(array $i, Ratios $now, ?Ratios $before = null): array
    {
        $t = $this->text['ratios'][$i['key']];
        $m = fn (?float $v) => $v === null ? 'belum ada data' : money($v);
        $vars = ['a' => $m($i['a']), 'b' => $m($i['b']), 'gap' => money($i['gap'] ?? 0), 'x' => $m($i['extra']['x'] ?? null), 'y' => $m($i['extra']['y'] ?? null),
            'years' => $i['extra']['years'] ?? '', 'monthly' => money($i['extra']['monthly'] ?? 0), 'age' => $now->f['profile']['age'] ?? ''];
        $known = ! in_array($i['status'], ['none', 'na']);
        $meaning = $t[$i['status']] ?? $t['info'] ?? '';
        if (! $known) {
            $meaning = $this->text[$i['why'] ?? ''] ?? $t[$i['why'] ?? ''] ?? $t['none'] ?? $t['na'];
        } elseif ($i['key'] === 'networth' && $i['value'] < 0) {
            $meaning = $t['minus'];
        } elseif ($i['key'] === 'invest' && $i['status'] !== 'good' && $vars['age'] !== '') {
            $meaning .= ' '.($vars['age'] < 35 ? $t['young'] : ($vars['age'] >= 45 ? $t['old'] : ''));
        }
        $old = $before?->items[$i['key']]['value'] ?? null;
        $trend = null;
        if ($known && $old !== null && $i['value'] !== null) {
            $d = round($i['value'] - $old, 1);
            $up = in_array($i['key'], ['networth', 'freedom', 'premium']) || $i['better'] === 'high';
            $trend = ['text' => abs($d) < 0.05 ? 'Tetap sejak 3 bulan sebelumnya' : ($d > 0 ? 'Naik ' : 'Turun ').($i['unit'] === 'percent' ? qty(abs($d), 1).' poin' : self::value(abs($d), $i['unit'])).' dari 3 bulan sebelumnya',
                'tone' => abs($d) < 0.05 ? 'none' : (($d > 0) === $up ? 'good' : 'bad')];
        }

        return $i + ['name' => $t['name'], 'text' => $i['key'] === 'leverage' && $known && $i['value'] === null ? 'Tanpa aset' : self::value($i['value'], $i['unit']), 'target' => self::target($i),
            'formula' => $known ? self::fill($t['formula'], $vars) : null, 'meaning' => trim(self::fill($meaning, $vars)), 'cause' => $known ? $this->cause($i, $now) : null, 'trend' => $trend,
            'gapText' => $known && $i['status'] !== 'info' ? ($i['gap'] > 0 ? money($i['gap']).' lagi menuju sehat' : 'Sudah di batas sehat') : null,
            'act' => $known && ($i['status'] === 'info' || $i['gap'] > 0) ? self::fill($t['act'], $vars) : null];
    }

    /** Hal yang paling membebani sebuah rasio. */
    private function cause(array $i, Ratios $r): ?string
    {
        $say = fn (string $key, array $v) => self::fill($this->text['cause'][$key], $v);
        $top = function (?string $class) use ($r) {
            $rows = array_filter($r->f['categories'], fn ($c) => $class === null || $c['class'] === $class);

            return $rows ? array_reduce($rows, fn ($a, $c) => $a === null || $c['amount'] > $a['amount'] ? $c : $a) : null;
        };
        $debt = function (string $field, ?string $kind = null) use ($r) {
            $rows = array_filter($r->f['debts'], fn ($d) => $d[$field] > 0 && ($kind === null || Ratios::kind($d) === $kind));

            return $rows ? array_reduce($rows, fn ($a, $d) => $a === null || $d[$field] > $a[$field] ? $d : $a) : null;
        };
        $row = match ($i['key']) {
            'spending', 'saving' => $top(null), 'needs', 'lifestyle' => $top($i['key']), 'instalment' => $debt('pay'), 'consumptive' => $debt('pay', 'consumptive'), 'housing' => $debt('pay', 'mortgage'),
            'leverage', 'current' => $debt('balance'), default => null,
        };
        if (in_array($i['key'], ['spending', 'saving']) && ($d = $debt('pay')) && (! $row || $d['pay'] > $row['amount'])) {
            $row = ['name' => $d['name'], 'amount' => $d['pay']];
        }

        return match (true) {
            in_array($i['key'], ['spending', 'saving', 'needs', 'lifestyle']) && $row => $say($i['key'], ['name' => $row['name'], 'amount' => money($row['amount'])]),
            in_array($i['key'], ['instalment', 'consumptive', 'housing']) && $row => $say('instalment', ['name' => $row['name'], 'amount' => money($row['pay'])]),
            in_array($i['key'], ['leverage', 'current']) && $row => $say('debt', ['name' => $row['name'], 'amount' => money($row['balance'])]),
            $i['key'] === 'reserve' => $say('reserve', ['amount' => money($i['b']), 'target' => $r->sum['target']]),
            $i['key'] === 'invest' && $r->f['assets']['use'] > 0 => $say('invest', ['amount' => money($r->f['assets']['use'])]),
            $i['key'] === 'retirement' => $say('retirement', ['amount' => money(max(0, $r->f['invest_new'] ?? 0))]),
            $i['key'] === 'life' => $say('life', ['count' => $r->f['profile']['dependants'], 'amount' => money($r->sum['debt'])]),
            default => null,
        };
    }
}
