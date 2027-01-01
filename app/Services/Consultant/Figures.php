<?php

namespace App\Services\Consultant;

use App\Models\Category;
use App\Models\Debt;
use App\Models\FinancialProfile;
use App\Models\Goal;
use App\Models\Investment;
use App\Models\Household;
use App\Services\Accounting\Journal;
use Illuminate\Support\Carbon;
use Illuminate\Support\Collection;

/**
 * Mengumpulkan angka dari catatan pengguna untuk Ratios. Tidak menilai apa pun.
 * Transfer antar rekening sendiri tidak ikut karena jurnalnya tidak menyentuh akun pemasukan atau pengeluaran.
 */
class Figures
{
    /** @var array<string, string> kode akun => kelompok */
    public array $classes = [];

    /** @var array<string, true> kategori buatan sendiri yang belum dikelompokkan */
    private array $loose = [];

    private Collection $debts;

    private Collection $investments;

    private Collection $accounts;

    private Collection $goals;

    private array $profile;

    /** Hari pertama bulan lengkap pertama. */
    private ?Carbon $first = null;

    public function __construct(private Household $home, private Journal $journal, private array $config)
    {
        $this->debts = Debt::where('household_id', $home->id)->where('direction', 'payable')->with('payments')->orderBy('id')->get();
        $this->investments = Investment::where('household_id', $home->id)->with(['trades', 'prices'])->get();
        $this->accounts = $home->accounts()->where('type', 'credit')->orderBy('id')->get();
        $this->goals = Goal::where('household_id', $home->id)->withSum('entries', 'amount')->orderBy('id')->get();
        $this->profile = FinancialProfile::resolve($home)['values'];
        $this->classify();
        foreach ($journal->entries as $e) {
            if ($e->activity === 'operating') {
                $d = Carbon::parse($e->date);
                // Bulan pertama yang baru dimulai setelah tanggal 7 dianggap belum lengkap.
                $this->first = $d->day <= 7 ? $d->startOfMonth() : $d->startOfMonth()->addMonth();
                break;
            }
        }
    }

    private function classify(): void
    {
        $rows = Category::where('household_id', $this->home->id)->get()->keyBy('id');
        $known = $this->config['classes'];
        foreach ($rows as $c) {
            $up = $c->parent_id ? $rows[$c->parent_id] : null;
            $class = $c->system_key === 'debt_interest' ? 'interest' : $c->analysis_class ?? $known[$c->code] ?? $up?->analysis_class ?? ($up ? $known[$up->code] ?? null : null);
            if ($class === null) {
                $this->loose[$c->code] = true;
            }
            $this->classes[$c->code] = $class ?? ($c->type === 'income' ? 'routine' : 'other');
        }
    }

    /** Bulan-bulan lengkap, terbaru di akhir. */
    public function months(int $limit): array
    {
        $list = [];
        for ($m = today()->startOfMonth()->subMonth(); $this->first && $m->gte($this->first) && count($list) < $limit; $m = $m->copy()->subMonth()) {
            array_unshift($list, $m->format('Y-m'));
        }

        return $list;
    }

    /** Angka per tanggal $date. Rata-rata memakai bulan lengkap sebelum bulan $anchor (hari pertama bulan). */
    public function at(string $date, ?string $anchor = null): array
    {
        $live = $anchor === null;
        $anchor = $anchor ? Carbon::parse($anchor) : Carbon::parse($date)->startOfMonth();
        $n = $this->first ? min($this->config['average_months'], max(0, (int) $this->first->diffInMonths($anchor))) : 0;
        $from = $anchor->copy()->subMonths($n)->toDateString();
        $to = $anchor->toDateString();

        $sum = [];
        foreach ($this->journal->entries as $e) {
            if ($n && $e->activity === 'operating' && $e->date >= $from && $e->date < $to) {
                foreach ($e->lines as $code => $v) {
                    if (isset($this->classes[$code])) {
                        $sum[$code] = ($sum[$code] ?? 0) + $v;
                    }
                }
            }
        }
        $income = ['routine' => 0.0, 'passive' => 0.0, 'irregular' => 0.0];
        $spend = ['needs' => 0.0, 'lifestyle' => 0.0, 'premium' => 0.0, 'social' => 0.0, 'other' => 0.0];
        $categories = [];
        $loose = false;
        foreach ($sum as $code => $v) {
            $class = $this->classes[$code];
            $v = $v / 100 / $n;
            $loose = $loose || isset($this->loose[$code]);
            if (isset($income[$class])) {
                $income[$class] -= $v;
            } elseif (isset($spend[$class])) {
                $spend[$class] += $v;
                $categories[] = ['code' => (string) $code, 'name' => $this->journal->coa->accounts[$code]->name, 'class' => $class, 'amount' => $v];
            }
        }

        $balance = $this->journal->balances(null, $date);
        $assets = ['liquid' => 0.0, 'invest' => 0.0, 'use' => 0.0, 'other' => 0.0];
        $owed = $short = 0.0;
        foreach ($balance as $code => $v) {
            $a = $this->journal->coa->accounts[$code];
            $v /= 100;
            $own = $this->journal->coa->isCash($code) || str_starts_with($code, '2-10');
            if ($own ? $v > 0 : $a->type === 'asset') {
                $assets[$own ? 'liquid' : ['Investasi' => 'invest', 'Aset tetap' => 'use'][$a->section] ?? 'other'] += $v;
            } elseif ($own || $a->type === 'liability') {
                $owed -= $v;
                $short -= $own || $a->section === 'Liabilitas jangka pendek' ? $v : 0;
            }
        }
        $deposit = min($assets['invest'], $this->deposits($date));
        $assets['invest'] -= $deposit;
        $assets['liquid'] += $deposit;

        $debts = [...$this->loans($date, $live), ...$this->cards($date, $balance)];
        $listed = array_sum(array_column($debts, 'balance'));
        $listedShort = array_sum(array_map(fn ($d) => in_array($d['type'], ['mortgage', 'vehicle', 'business']) ? 0 : $d['balance'], $debts));
        $net = array_sum($assets) - $owed;
        $past = function (int $months) use ($date, $net) {
            $day = Carbon::parse($date)->subMonthsNoOverflow($months)->toDateString();
            $start = $this->journal->entries[0]->date ?? null;

            return $start && $start <= $day ? round($net - $this->net($day), 2) : null;
        };

        return [
            'months' => $n, 'from' => $from, 'to' => $to,
            'income' => $income['routine'] + $income['passive'] > 0 ? $income['routine'] + $income['passive'] : null,
            'routine' => $income['routine'], 'passive' => $income['passive'], 'irregular' => $income['irregular'],
            'spend' => array_sum($spend) > 0 ? $spend : null, 'categories' => $categories, 'invest_new' => $n ? $this->bought($from, $to) / $n : null,
            'assets' => $assets, 'debts' => $debts, 'debt_other' => round(max(0, $owed - $listed), 2), 'due_other' => round(max(0, $short - $listedShort), 2),
            'networth_month' => $past(1), 'networth_year' => $past(12), 'unclassified' => $loose,
            'profile' => $this->person($date), 'goals' => $this->goals($date),
        ];
    }

    /** Pokok utang yang dibayar pada satu rentang tanggal. */
    public function principal(string $from, string $to): float
    {
        return (float) $this->debts->flatMap->payments->filter(fn ($p) => $p->date->toDateString() >= $from && $p->date->toDateString() <= $to)->sum('principal');
    }

    private function net(string $date): float
    {
        $net = 0;
        foreach ($this->journal->balances(null, $date) as $code => $v) {
            $net += in_array($this->journal->coa->accounts[$code]->type, ['asset', 'liability']) ? $v : 0;
        }

        return $net / 100;
    }

    private function person(string $date): array
    {
        $p = $this->profile;

        return [
            'age' => $p['birth_date'] ? (int) $p['birth_date']->diffInYears($date) : null, 'marital' => $p['marital'], 'dependants' => $p['dependants'], 'income_type' => $p['income_type'],
            'retire_age' => $p['retire_age'], 'health' => $p['health'], 'life_cover' => $p['life_cover'], 'no_debt' => $p['no_debt'], 'no_invest' => $p['no_invest'],
            'assumptions' => array_intersect_key($p, array_flip(['inflation', 'return_before', 'return_after', 'years', 'spending_share'])),
        ];
    }

    private function goals(string $date): array
    {
        return $this->goals->map(fn ($g) => [
            'id' => $g->id, 'name' => $g->name, 'type' => $g->type, 'target' => (float) $g->target_amount, 'saved' => (float) $g->entries_sum_amount,
            'months' => $g->target_date ? max(0, ($g->target_date->year - (int) substr($date, 0, 4)) * 12 + $g->target_date->month - (int) substr($date, 5, 2)) : null,
            'date' => $g->target_date?->toDateString(),
        ])->all();
    }

    /** Deposito yang jatuh tempo dalam 12 bulan dihitung sebagai aset lancar. */
    private function deposits(string $date): float
    {
        $limit = Carbon::parse($date)->addYear()->toDateString();

        return $this->investments->filter(fn ($i) => $i->type === 'deposit' && $i->maturity_date && $i->maturity_date->toDateString() <= $limit)->sum(function ($i) use ($date) {
            $qty = $i->trades->filter(fn ($t) => $t->date->toDateString() <= $date)->sum(fn ($t) => ['buy' => 1, 'sell' => -1][$t->side] ?? 0 ? ($t->side === 'buy' ? $t->quantity : -$t->quantity) : 0);

            return max(0, $qty) * (float) ($i->prices->filter(fn ($p) => $p->date->toDateString() <= $date)->last()?->price ?? 0);
        });
    }

    /** Pembelian investasi dari rekening dikurangi penjualannya. */
    private function bought(string $from, string $to): float
    {
        return (float) $this->investments->flatMap->trades->filter(fn ($t) => $t->account_id && $t->date->toDateString() >= $from && $t->date->toDateString() < $to)
            ->sum(fn ($t) => $t->side === 'buy' ? $t->quantity * $t->price + $t->fee : ($t->side === 'sell' ? $t->fee - $t->quantity * $t->price : 0));
    }

    private function loans(string $date, bool $live): array
    {
        $rows = [];
        $day = Carbon::parse($date);
        foreach ($this->debts as $d) {
            if ($d->start_date->toDateString() > $date) {
                continue;
            }
            $payments = $d->payments->filter(fn ($p) => $p->date->toDateString() <= $date);
            $balance = round((float) $d->initial_balance - (float) $payments->sum('principal'), 2);
            if ($balance <= 0) {
                continue;
            }
            $row = ['key' => 'd'.$d->id, 'name' => $d->name, 'type' => $d->type, 'purpose' => $d->purpose, 'apr' => (float) $d->apr, 'balance' => $balance];
            $row['pay'] = round(min((float) $d->minimum_payment, $balance * (1 + Payoff::rate($row))), 2);
            $row['left'] = $d->tenor_months ? max(0, $d->tenor_months - (int) $d->start_date->copy()->startOfMonth()->diffInMonths($day->copy()->startOfMonth())) : null;
            if ($live && $d->due_day) {
                $row += $this->due($d->due_day, $d->start_date, $day, $payments->map(fn ($p) => $p->date->format('Y-m'))->unique()->all());
            }
            $rows[] = $row;
        }

        return $rows;
    }

    /** Cicilan bulan ini dan bulan sebelumnya yang belum tercatat dibayar. */
    private function due(int $dueDay, Carbon $start, Carbon $day, array $paid): array
    {
        $at = fn (Carbon $m) => $m->copy()->day(min($dueDay, $m->daysInMonth));
        $month = $day->copy()->startOfMonth();
        $now = $at($month);
        $done = in_array($month->format('Y-m'), $paid);
        $missed = 0;
        for ($m = $month->copy()->subMonth(); $missed < $this->config['debt']['missed_max'] && $at($m)->gt($start) && ! in_array($m->format('Y-m'), $paid); $m = $m->copy()->subMonth()) {
            $missed++;
        }
        $late = ! $done && $now->lt($day) && $now->gt($start);
        $next = $done || $now->lt($day) ? $at($month->copy()->addMonth()) : $now;

        return ['missed' => $missed, 'late' => $late, 'paid' => false, 'due_in' => (int) $day->copy()->startOfDay()->diffInDays($next)];
    }

    /** Rekening kartu kredit dan paylater yang bersaldo minus. Belanja dua bulan terakhir dianggap tagihan berjalan, sisanya tagihan lama. */
    private function cards(string $date, array $balance): array
    {
        $rows = [];
        $since = Carbon::parse($date)->startOfMonth()->subMonth()->toDateString();
        foreach ($this->accounts as $a) {
            $code = $this->journal->coa->byAccount[$a->id];
            $owed = -($balance[$code] ?? 0) / 100;
            if ($owed <= 0) {
                continue;
            }
            $new = 0;
            foreach ($this->journal->entries as $e) {
                if ($e->activity === 'operating' && $e->date >= $since && $e->date <= $date && ($e->lines[$code] ?? 0) < 0) {
                    $new -= $e->lines[$code] / 100;
                }
            }
            $rows[] = ['key' => 'a'.$a->id, 'name' => $a->name, 'type' => 'credit_card', 'purpose' => 'consumptive', 'apr' => (float) $this->config['debt']['credit_apr'], 'estimated' => true, 'card' => true,
                'balance' => $owed, 'pay' => round(max(0, $owed - $new) * $this->config['debt']['credit_minimum'] / 100, 2)];
        }

        return $rows;
    }
}
