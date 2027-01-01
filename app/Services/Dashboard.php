<?php

namespace App\Services;

use App\Models\Investment;
use App\Models\Household;
use App\Services\Accounting\Coa;
use App\Services\Accounting\Journal;
use Illuminate\Support\Carbon;
use Illuminate\Support\Collection;

/** Ringkasan untuk Beranda selain saldo dan transaksi terbaru. */
class Dashboard
{
    /** Pengeluaran bulan berjalan per kelompok kategori: lima terbesar, sisanya digabung. */
    public function categories(Household $home): Collection
    {
        $rows = $this->byGroup($home, today()->startOfMonth(), today()->endOfMonth());
        $top = $rows->take(5);
        if ($rows->count() > 5) {
            $top->push((object) ['id' => null, 'name' => 'Lainnya', 'icon' => 'ellipsis', 'total' => round($rows->slice(5)->sum('total'), 2)]);
        }

        return $top->values();
    }

    private function byGroup(Household $home, Carbon $from, Carbon $to): Collection
    {
        return $home->transactions()->where('type', 'expense')->whereBetween('date', [$from->toDateString(), $to->toDateString()])
            ->groupBy('category_id')->selectRaw('category_id, SUM(amount) AS total')->with('category.parent')->get()
            ->groupBy(fn ($r) => $r->category?->parent_id ?? $r->category_id ?? 0)
            ->map(function ($g) {
                $c = $g[0]->category?->parent ?? $g[0]->category;

                return (object) ['id' => $c?->id, 'name' => $c?->name ?? 'Belum ditentukan', 'icon' => $c?->icon ?? 'tag', 'total' => (float) $g->sum('total')];
            })->sortByDesc('total')->values();
    }

    public function people(Household $home): Collection
    {
        return $home->transactions()->where('type', 'expense')->whereBetween('date', month_range(today()->format('Y-m')))
            ->groupBy('beneficiary_id')->selectRaw('beneficiary_id, SUM(amount) AS total')->with('beneficiary')->get()
            ->map(fn ($r) => (object) ['name' => $r->beneficiary?->name ?? 'Umum', 'icon' => $r->beneficiary?->icon ?? 'house', 'total' => (float) $r->total])
            ->sortByDesc('total')->values();
    }

    /** Pengeluaran per hari pada bulan berjalan: tanggal => jumlah. */
    public function daily(Household $home): array
    {
        $rows = $home->transactions()->where('type', 'expense')->whereBetween('date', month_range(today()->format('Y-m')))
            ->groupBy('date')->selectRaw('date, SUM(amount) AS total')->get()->mapWithKeys(fn ($r) => [$r->date->day => (float) $r->total]);

        return collect(range(1, today()->daysInMonth))->mapWithKeys(fn ($d) => [$d => $rows[$d] ?? 0.0])->all();
    }

    /**
     * Kekayaan, utang, dan modal beserta isinya, dari jurnal yang sama dengan laporan posisi keuangan.
     *
     * @return object{asset:float, debt:float, equity:float, groups:array, debts:array, capital:array}
     */
    public function position(Journal $journal): object
    {
        $coa = $journal->coa;
        $account = array_flip($coa->byAccount);
        $groups = ['accounts' => [], 'investments' => [], 'assets' => [], 'receivables' => []];
        $debts = [];
        $capital = ['Modal awal' => 0, 'Sisa pemasukan yang terkumpul' => 0, 'Kenaikan nilai yang belum dijual' => 0];
        $item = fn (string $code, int $v) => (object) ['name' => $coa->accounts[$code]->name, 'value' => $v / 100, 'account' => $account[$code] ?? null];
        // Akumulasi penyusutan mengurangi kelompok asetnya, jadi yang tampil nilai bukunya.
        $book = array_flip(Coa::DEPRECIATION);
        $balances = $journal->balances(null, today()->toDateString());
        foreach ($balances as $code => $v) {
            if (isset($book[$code])) {
                $main = Coa::ASSET[$book[$code]];
                $balances[$main] = ($balances[$main] ?? 0) + $v;
                unset($balances[$code]);
            }
        }
        foreach (array_filter($balances) as $code => $v) {
            $a = $coa->accounts[$code];
            $own = isset($account[$code]);
            match (true) {
                $own && $v > 0 => $groups['accounts'][] = $item($code, $v),
                $own, $a->type === 'liability' => $debts[] = $item($code, -$v),
                $code === Coa::RECEIVABLE => $groups['receivables'][] = $item($code, $v),
                str_starts_with($code, '1-2') && $a->section === 'Investasi' && in_array($code, Coa::INVESTMENT) => $groups['investments'][] = $item($code, $v),
                $a->type === 'asset' => $groups['assets'][] = $item($code, $v),
                $a->type === 'equity' => $capital['Modal awal'] -= $v,
                $a->type === 'oci' => $capital['Kenaikan nilai yang belum dijual'] -= $v,
                default => $capital['Sisa pemasukan yang terkumpul'] -= $v,
            };
        }
        $sort = fn (array $rows) => collect($rows)->sortByDesc('value')->values()->all();
        $groups = array_map($sort, $groups);
        $asset = array_sum(array_map(fn ($g) => array_sum(array_column($g, 'value')), $groups));
        $debt = array_sum(array_column($debts, 'value'));

        return (object) ['asset' => $asset, 'debt' => $debt, 'equity' => $asset - $debt, 'groups' => $groups, 'debts' => $sort($debts),
            'capital' => array_map(fn ($v) => $v / 100, $capital)];
    }

    public function investments(Household $home): object
    {
        $rows = Investment::where('household_id', $home->id)->where('quantity', '>', 0)->get()
            ->map(fn ($i) => (object) ['id' => $i->id, 'name' => $i->name, 'type' => $i->type, 'value' => $i->value(), 'cost' => $i->costBasis(), 'gain' => round($i->value() - $i->costBasis(), 2)]);

        return (object) ['value' => $rows->sum('value'), 'cost' => $rows->sum('cost'), 'gain' => round($rows->sum('gain'), 2),
            'rows' => $rows->sortByDesc(fn ($r) => abs($r->gain))->take(4)->values()];
    }

    /**
     * Kalimat singkat tentang bulan ini. Perbandingan memakai rentang tanggal yang sama di bulan lalu.
     *
     * @return array<int, object{icon:string, title:string, text:string, url:string}>
     */
    public function insights(Household $home, Collection $budgets): array
    {
        $start = today()->startOfMonth();
        $last = $start->copy()->subMonth();
        $until = today()->isLastOfMonth() ? $last->copy()->endOfMonth() : $last->copy()->day(min(today()->day, $last->daysInMonth));
        $before = $this->byGroup($home, $last, $until)->pluck('total', 'id');
        $moves = $this->byGroup($home, $start, today())->map(fn ($r) => (object) ['name' => $r->name, 'icon' => $r->icon, 'diff' => $r->total - ($before[$r->id] ?? 0)]);
        $out = [];
        if ($before->isNotEmpty() && ($up = $moves->sortByDesc('diff')->first()) && $up->diff > 0) {
            $out[] = (object) ['icon' => $up->icon, 'title' => "{$up->name} naik ".money($up->diff), 'text' => 'Dibanding tanggal yang sama bulan lalu', 'url' => route('budgets.index')];
        }
        if ($big = $home->transactions()->where('type', 'expense')->whereBetween('date', [$start->toDateString(), today()->toDateString()])->with('category')->orderByDesc('amount')->first()) {
            $out[] = (object) ['icon' => 'receipt', 'title' => 'Terbesar: '.($big->description ?: $big->category?->name), 'text' => money($big->amount).', '.$big->date->translatedFormat('j F'), 'url' => route('transactions.index', ['type' => 'expense'])];
        }
        $set = $budgets->where('budget', '>', 0);
        $over = $set->filter(fn ($r) => $r->spent > $r->budget);
        if ($set->isNotEmpty()) {
            $out[] = $over->isEmpty()
                ? (object) ['icon' => 'circle-check', 'title' => 'Semua anggaran masih aman', 'text' => 'Sisa '.money($set->sum('budget') - $set->sum('spent')).' dari '.$set->count().' anggaran', 'url' => route('budgets.index')]
                : (object) ['icon' => 'circle-alert', 'title' => $over->count().' anggaran sudah lewat', 'text' => $over->map(fn ($r) => $r->category->name)->take(3)->implode(', '), 'url' => route('budgets.index')];
        }

        return $out;
    }
}
