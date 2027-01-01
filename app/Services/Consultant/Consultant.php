<?php

namespace App\Services\Consultant;

use App\Models\Household;
use App\Services\Accounting\Journal;
use Illuminate\Support\Carbon;

/** Merangkai angka, rasio, dan saran menjadi satu hasil siap tampil. */
class Consultant
{
    public Figures $source;

    public Ratios $now;

    public ?Ratios $before = null;

    public Advisor $advisor;

    public Words $words;

    /** @var array<string, array> */
    public array $ratios = [];

    public array $complete;

    public array $config;

    public array $text;

    /** $to: akhir bulan laporan (Y-m-d). Kosong berarti hari ini. */
    public function __construct(private Household $home, private Journal $journal, ?string $to = null)
    {
        $this->config = config('analysis');
        $this->text = config('analysis_text');
        $this->words = new Words($this->text);
        $this->source = new Figures($home, $journal, $this->config);
        $today = today()->toDateString();
        $past = $to !== null && $to < $today;
        $date = $past ? $to : $today;
        $anchor = $past ? Carbon::parse($to)->addDay()->startOfMonth() : today()->startOfMonth();
        $this->now = new Ratios($this->source->at($date, $past ? $anchor->toDateString() : null), $this->config);
        $was = $anchor->copy()->subMonths(3);
        $f = $this->source->at($was->copy()->subDay()->toDateString(), $was->toDateString());
        if ($f['months']) {
            $this->before = new Ratios($f, $this->config);
        }
        $this->advisor = new Advisor($this->now, $this->text, $date);
        foreach ($this->now->items as $key => $i) {
            $this->ratios[$key] = $this->words->ratio($i, $this->now, $this->before);
        }
        $this->complete = $this->now->completeness();
    }

    /** Rasio terbaik atau terburuk, paling banyak tiga. Yang bahaya didahulukan, lalu kelompok berbobot besar. */
    public function pick(bool $strong): array
    {
        $rows = array_values(array_filter($this->ratios, fn ($r) => $r['scored'] && in_array($r['status'], $strong ? ['good'] : ['bad', 'watch'])));
        $weight = fn ($r) => $this->config['groups'][$r['group']]['weight'];
        usort($rows, fn ($a, $b) => [$b['status'] === 'bad', $weight($b), $a['no']] <=> [$a['status'] === 'bad', $weight($a), $b['no']]);

        return array_slice($rows, 0, 3);
    }

    public function summary(): string
    {
        return $this->advisor->summary($this->pick(true), $this->pick(false));
    }

    /** @return array<int, array{key:string, name:string, why:string}> */
    public function missing(): array
    {
        return array_map(fn ($k) => ['key' => $k, 'name' => $this->text['missing'][$k][0], 'why' => $this->text['missing'][$k][1]], $this->complete['missing']);
    }

    /** Arus kas, kekayaan bersih, dan skor per bulan lengkap, paling banyak 12 bulan. */
    public function history(int $limit = 12): array
    {
        $rows = [];
        foreach ($this->source->months($limit) as $m) {
            $start = Carbon::createFromFormat('!Y-m', $m);
            $end = $start->copy()->endOfMonth()->toDateString();
            $r = new Ratios($this->source->at($end, $start->copy()->addMonth()->toDateString()), $this->config);
            $in = $out = 0;
            foreach ($this->journal->entries as $e) {
                if ($e->activity === 'operating' && $e->date >= $start->toDateString() && $e->date <= $end) {
                    foreach ($e->lines as $code => $v) {
                        $type = $this->journal->coa->accounts[$code]->type;
                        $in -= $type === 'income' ? $v : 0;
                        $out += $type === 'expense' ? $v : 0;
                    }
                }
            }
            $rows[] = ['month' => $m, 'income' => $in / 100, 'expense' => $out / 100 + $this->source->principal($start->toDateString(), $end), 'networth' => round($r->sum['networth'], 2), 'score' => $r->score['value']];
        }

        return $rows;
    }

    /** Tujuan keuangan dengan setoran bulanan yang diperlukan. */
    public function goals(): array
    {
        return array_map(function ($g) {
            $lack = max(0, $g['target'] - $g['saved']);

            return $g + ['lack' => $lack, 'percent' => $g['target'] > 0 ? min(100, round($g['saved'] / $g['target'] * 100, 1)) : null, 'need' => $lack > 0 && $g['months'] !== null ? $lack / max(1, $g['months']) : null, 'late' => $lack > 0 && $g['months'] === 0];
        }, $this->now->f['goals']);
    }

    /** Uang tambahan yang disarankan untuk mempercepat utang, sebagai isian awal perbandingan strategi. */
    public function extra(): float
    {
        return (float) (collect($this->advisor->items)->firstWhere('key', 'high-debt')['monthly'] ?? collect($this->advisor->items)->firstWhere('key', 'low-debt')['monthly'] ?? 0);
    }

    public function payoff(float $extra): array
    {
        $debts = array_map(fn ($d) => ['pay' => max($d['pay'], empty($d['card']) ? 0 : round($d['balance'] * $this->config['debt']['credit_minimum'] / 100, 2))] + $d, $this->now->f['debts']);

        return $debts ? ['minimum' => Payoff::simulate($debts, 'minimum'), 'snowball' => Payoff::simulate($debts, 'snowball', $extra), 'avalanche' => Payoff::simulate($debts, 'avalanche', $extra)] : [];
    }

    /** Hasil simulasi "bagaimana jika": rasio yang berubah dan skornya. */
    public function whatIf(array $x): array
    {
        $new = new Ratios(Scenario::whatIf($this->now->f, $x, $this->config), $this->config);
        $rows = [];
        foreach ($new->items as $k => $i) {
            $old = $this->now->items[$k];
            if ($i['value'] !== null && $k !== 'premium' && ($old['value'] === null || abs($old['value'] - $i['value']) >= 0.05)) {
                $rows[] = ['name' => $this->text['ratios'][$k]['name'], 'from' => Words::value($old['value'], $i['unit']), 'to' => Words::value($i['value'], $i['unit']), 'before' => $old['status'], 'after' => $i['status'],
                    'tone' => $old['value'] === null ? 'none' : (($i['value'] > $old['value']) === (in_array($k, ['networth', 'freedom']) || $i['better'] === 'high') ? 'good' : 'bad')];
            }
        }
        $old = $this->now->sum['surplus'];
        $s = $new->sum['surplus'];
        $spend = $this->now->f['spend'];
        $status = fn (Ratios $r) => array_map(fn ($i) => $i['status'], $r->items);
        $notes = [];
        if ($spend !== null) {
            $class = $x['class'] ?? 'lifestyle';
            if (-($x['spend'] ?? 0) > $spend[$class]) {
                $notes[] = 'Pengurangan dihitung paling banyak '.money($spend[$class]).', yaitu rata-rata pengeluaran '.($class === 'needs' ? 'kebutuhan pokok' : 'gaya hidup').' Anda per bulan.';
            }
            $room = max(0, $spend['lifestyle'] + ($class === 'lifestyle' ? $x['spend'] ?? 0 : 0));
            if (($x['saving'] ?? 0) > $room) {
                $notes[] = 'Tabungan hanya bisa naik '.money($room).' karena diambil dari pos gaya hidup.';
            }
        }
        if ($this->now->score['value'] !== null && $status($new) === $status($this->now)) {
            $notes[] = 'Skor tetap karena belum ada rasio yang melewati batas statusnya.';
        }

        return ['rows' => $rows, 'score' => ['from' => $this->now->score['value'], 'to' => $new->score['value'], 'name' => $new->score['name'], 'tone' => $new->score['tone']],
            'surplus' => $s === null || $old === null ? null : ['from' => money($old), 'to' => money($s), 'tone' => $s >= $old ? 'good' : 'bad'], 'notes' => $notes];
    }
}
