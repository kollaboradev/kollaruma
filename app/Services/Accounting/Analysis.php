<?php

namespace App\Services\Accounting;

use App\Models\Investment;
use App\Models\Household;
use Illuminate\Support\Carbon;

/**
 * Imbal hasil investasi, modal, dan aset untuk satu periode, diturunkan dari jurnal. Semua nilai uang dalam sen.
 * Rasio kesehatan keuangan, skor, dan saran ada di App\Services\Consultant.
 */
class Analysis
{
    public const STATUS = ['good' => 'Sehat', 'watch' => 'Waspada', 'bad' => 'Bahaya', 'info' => 'Informasi', 'none' => 'Belum diisi', 'na' => 'Tidak berlaku'];

    public Coa $coa;

    /** @var array<string, int|float|null> */
    public array $figures;

    /** @var array<int, object{key:string, group:string, name:string, unit:string, value:?float, status:string, target:string, basis:string}> */
    public array $ratios = [];

    public function __construct(private Household $home, private string $from, private string $to, ?Journal $journal = null)
    {
        $journal ??= new Journal($home);
        $this->coa = $journal->coa;
        $this->figures = $this->measure($journal);
        $this->ratios();
    }

    public static function months(Household $home, int $months, ?Journal $journal = null): self
    {
        return new self($home, today()->startOfMonth()->subMonths($months - 1)->toDateString(), today()->endOfMonth()->toDateString(), $journal);
    }

    /** Aset dan utang pada satu kumpulan saldo. Rekening bersaldo minus dihitung sebagai utang. */
    private function split(array $balances): array
    {
        $r = ['asset' => 0, 'debt' => 0];
        foreach ($balances as $code => $v) {
            $a = $this->coa->accounts[$code];
            if (! in_array($a->type, ['asset', 'liability'])) {
                continue;
            }
            $own = str_starts_with($code, '2-10') || $this->coa->isCash($code);
            if ($own ? $v > 0 : $a->type === 'asset') {
                $r['asset'] += $v;
            } else {
                $r['debt'] -= $v;
            }
        }

        return $r;
    }

    private function measure(Journal $journal): array
    {
        $end = $journal->balances(null, $this->to);
        $begin = $journal->balances(null, Carbon::parse($this->from)->subDay()->toDateString());
        // Catatan yang baru didaftarkan di periode ini dihitung sebagai modal di awal, supaya saldo awal tidak dianggap keuntungan.
        $first = null;
        foreach ($journal->entries as $e) {
            if ($e->date > $this->to) {
                continue;
            }
            if ($e->activity === 'operating') {
                $first ??= $e->date;
            }
            if ($e->date >= $this->from && array_filter(array_keys($e->lines), fn ($c) => $this->coa->accounts[$c]->type === 'equity')) {
                foreach ($e->lines as $code => $v) {
                    $begin[$code] = ($begin[$code] ?? 0) + $v;
                }
            }
        }
        $since = $first && $first > $this->from ? $first : $this->from;
        $now = $this->split($end);
        $was = $this->split($begin);
        $net = 0;
        foreach ($journal->balances($this->from, $this->to) as $code => $v) {
            $net -= in_array($this->coa->accounts[$code]->type, ['income', 'expense']) ? $v : 0;
        }
        $bought = $yield = 0;
        foreach (Investment::where('household_id', $this->home->id)->with('trades')->get() as $i) {
            foreach ($i->trades->filter(fn ($t) => $t->date->toDateString() <= $this->to) as $t) {
                $bought += $t->side === 'buy' ? Journal::cents($t->quantity * $t->price + $t->fee) : 0;
                $yield += $t->side === 'income' ? Journal::cents($t->realized_gain) : 0;
            }
        }

        return $now + [
            'equity' => $now['asset'] - $now['debt'], 'equity_begin' => $was['asset'] - $was['debt'], 'asset_begin' => $was['asset'], 'net' => $net,
            'length' => (int) Carbon::parse($since)->startOfMonth()->diffInMonths(Carbon::parse($this->to)->startOfMonth()) + 1,
            'bought' => $bought, 'gain' => -($end[Coa::UNREALIZED] ?? 0) - ($end[Coa::INVESTMENT_GAIN] ?? 0) - ($end[Coa::INVESTMENT_LOSS] ?? 0) + $yield,
        ];
    }

    private function ratio(string $group, string $key, string $name, string $unit, int|float|null $value, ?callable $status, string $target, string $basis): void
    {
        $value = $value === null ? null : round($value, 1);
        $this->ratios[] = (object) ['key' => $key, 'group' => $group, 'name' => $name, 'unit' => $unit, 'value' => $value, 'status' => $value === null ? 'none' : ($status ? $status($value) : 'info'), 'target' => $target, 'basis' => $basis];
    }

    private function ratios(): void
    {
        $f = $this->figures;
        $m = fn ($v) => money($v / 100);
        $part = fn ($a, $b) => $b > 0 ? $a / $b * 100 : null;
        $equity = ($f['equity'] + $f['equity_begin']) / 2;
        $asset = ($f['asset'] + $f['asset_begin']) / 2;
        // Kekayaan sebaiknya tumbuh lebih cepat daripada harga barang. Patokan setahun disesuaikan dengan panjang periode.
        $length = $f['length'];
        $inflation = round(config('finance.inflation') * $length / 12, 1);
        $growth = fn ($v) => $v >= $inflation ? 'good' : ($v >= 0 ? 'watch' : 'bad');
        $max = fn ($good, $watch) => fn ($v) => $v <= $good ? 'good' : ($v <= $watch ? 'watch' : 'bad');
        $min = fn ($good, $watch) => fn ($v) => $v >= $good ? 'good' : ($v >= $watch ? 'watch' : 'bad');
        $above = 'Di atas inflasi, '.qty($inflation, 1).'% untuk '.$length.' bulan';

        $this->ratio('Imbal hasil', 'roi', 'ROI investasi', 'percent', $part($f['gain'], $f['bought']), $min(0, -10), 'Di atas 0%', 'Untung atau rugi '.$m($f['gain']).' dari modal '.$m($f['bought']).' sejak dibeli, termasuk yang belum dijual');
        $this->ratio('Imbal hasil', 'roe', 'ROE, imbal hasil modal', 'percent', $part($f['net'], $equity), $growth, $above, 'Surplus bersih '.$m($f['net']).' dari rata-rata modal '.$m($equity));
        $this->ratio('Imbal hasil', 'roa', 'ROA, imbal hasil aset', 'percent', $part($f['net'], $asset), $growth, $above, 'Surplus bersih '.$m($f['net']).' dari rata-rata aset '.$m($asset));
        $this->ratio('Imbal hasil', 'der', 'Utang terhadap modal', 'percent', $part($f['debt'], $f['equity']), $max(66.7, 100), 'Paling banyak 100%', 'Utang '.$m($f['debt']).' dibanding modal bersih '.$m($f['equity']));
    }

    public function get(string $key): object
    {
        return collect($this->ratios)->firstWhere('key', $key);
    }

    public static function text(object $r): string
    {
        return $r->value === null ? '-' : qty($r->value, 1).'%';
    }
}
