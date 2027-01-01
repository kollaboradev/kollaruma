<?php

namespace App\Http\Controllers;

use App\Services\Accounting\Analysis;
use App\Services\Accounting\Journal;
use App\Services\Consultant\Consultant;
use App\Services\CreditBills;
use App\Services\Dashboard;
use App\Services\Depreciation;
use App\Services\Ledger;
use App\Services\NetWorth;
use App\Services\Recurring;
use App\Support\Access;
use App\Support\Tenant;
use Illuminate\Http\Request;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\DB;

class DashboardController extends Controller
{
    public function index(Request $request, Ledger $ledger, NetWorth $netWorth, Depreciation $depreciation, Recurring $recurring, Dashboard $board)
    {
        $user = book();
        if (Tenant::isChild() || ! Access::allows('analysis.view')) {
            return $this->simple($ledger, $recurring);
        }
        // Tetap mutakhir walaupun penjadwal sedang mati.
        $recurring->run($user);
        $depreciation->syncAll($user);
        $now = $netWorth->snapshot($user);
        $month = today()->format('Y-m');
        $budgets = BudgetController::rows($month);
        $flow = self::flow($user, 6);
        $journal = new Journal($user);
        $consultant = new Consultant($user, $journal);

        return view('dashboard', [
            'now' => $now,
            'sharedPrivate' => Tenant::isFamily() ? DB::selectOne('SELECT app.shared_private_total() AS total')->total : null,
            'trend' => $user->snapshots()->orderByDesc('period')->limit(12)->get()->reverse()->values(),
            'accounts' => $ledger->accounts($user),
            'flow' => end($flow),
            'months' => $flow,
            'categories' => $board->categories($user),
            'people' => $board->people($user),
            'daily' => $board->daily($user),
            'position' => $board->position($journal),
            'consultant' => $consultant,
            'returns' => Analysis::months($user, 12, $journal),
            'runway' => $consultant->ratios['reserve']['value'],
            'invest' => $board->investments($user),
            'insights' => $board->insights($user, $budgets),
            'goals' => $user->goals()->withSum('entries', 'amount')->orderBy('target_date')->limit(3)->get(),
            'budgets' => $budgets->where('budget', '>', 0)->sortByDesc(fn ($r) => $r->spent / $r->budget)->take(4),
            'recent' => $user->transactions()->with(['account', 'toAccount', 'category', 'beneficiary', 'creator'])->orderByDesc('date')->orderByDesc('id')->limit(8)->get(),
            'due' => app(CreditBills::class)->due($user),
            'held' => $user->recurring()->where('is_active', true)->whereDate('next_date', '<=', today())->get(),
            'upcoming' => $this->upcoming($user),
        ]);
    }

    /** Hanya angka yang izinnya dimiliki; sisanya null dan tidak ditampilkan. */
    private function simple(Ledger $ledger, Recurring $recurring)
    {
        $home = book();
        $recurring->run($home);
        // Saldo dihitung dari transaksi, jadi perlu izin melihat semuanya.
        $all = ! Tenant::isFamily() || (Tenant::level('accounts.view') === 2 && Tenant::level('transactions.view') === 2);

        return view('simple', [
            'child' => Tenant::isChild(),
            'accounts' => $all ? $ledger->accounts($home) : null,
            'flow' => $home->transactions()->whereIn('type', ['income', 'expense'])->whereBetween('date', month_range(today()->format('Y-m')))->groupBy('type')->selectRaw('type, SUM(amount) AS total')->pluck('total', 'type'),
            'goals' => Access::allows('goals.view') ? $home->goals()->withSum('entries', 'amount')->orderBy('target_date')->limit(3)->get() : null,
            'recent' => Access::allows('transactions.view') ? $home->transactions()->with(['account', 'toAccount', 'category', 'beneficiary', 'creator'])->orderByDesc('date')->orderByDesc('id')->limit(8)->get() : null,
        ]);
    }

    public function report(Request $request)
    {
        $data = $request->validate(['from' => ['nullable', 'date_format:Y-m'], 'to' => ['nullable', 'date_format:Y-m', 'after_or_equal:from']], [], ['from' => 'bulan awal', 'to' => 'bulan akhir']);
        $to = $data['to'] ?? today()->format('Y-m');
        $from = $data['from'] ?? min($to, today()->format('Y-m'));
        $range = [month_range($from)[0], month_range($to)[1]];
        $user = book();
        // Rincian kategori dijumlahkan ke kelompoknya.
        $merge = fn ($rows, string $relation) => $rows->groupBy(fn ($r) => $r->$relation?->parent_id ?? $r->$relation?->id ?? 0)
            ->map(function ($g) use ($relation) {
                $item = $g[0]->$relation;
                $item = $item?->parent_id ? $item->parent : $item;

                return (object) ['name' => $item?->name ?? 'Belum ditentukan', 'icon' => $item?->icon ?? 'tag', 'total' => (float) $g->sum('total')];
            })->sortByDesc('total')->values();
        $group = fn (string $type, string $column, string $relation) => $user->transactions()->where('type', $type)->whereBetween('date', $range)
            ->groupBy($column)->selectRaw("$column, SUM(amount) AS total")->with($relation === 'category' ? 'category.parent' : $relation)->get();

        return view('reports', [
            'from' => $from, 'to' => $to,
            'flow' => self::flow($user, 12),
            'byCategory' => $merge($group('expense', 'category_id', 'category'), 'category'),
            'byBeneficiary' => $merge($group('expense', 'beneficiary_id', 'beneficiary'), 'beneficiary'),
            'byIncome' => $merge($group('income', 'category_id', 'category'), 'category'),
        ]);
    }

    /** Pemasukan dan pengeluaran per bulan untuk $months bulan terakhir. */
    private static function flow($user, int $months): array
    {
        $rows = [];
        $start = today()->startOfMonth()->subMonths($months - 1);
        for ($i = 0; $i < $months; $i++) {
            $m = $start->copy()->addMonths($i);
            $rows[$m->format('Y-m')] = (object) ['month' => $m, 'income' => 0.0, 'expense' => 0.0];
        }
        $user->transactions()->whereIn('type', ['income', 'expense'])->where('date', '>=', $start->toDateString())
            ->groupBy('date', 'type')->selectRaw('date, type, SUM(amount) AS total')->get()
            ->each(function ($r) use (&$rows) {
                if ($row = $rows[$r->date->format('Y-m')] ?? null) {
                    $row->{$r->type} += (float) $r->total;
                }
            });

        return array_values($rows);
    }

    /** Tagihan dan cicilan 30 hari ke depan. */
    private function upcoming($user)
    {
        $limit = today()->addDays(30);
        $items = $user->recurring()->where('is_active', true)->where('type', 'expense')->whereDate('next_date', '>', today())->whereDate('next_date', '<=', $limit)->get()
            ->map(fn ($r) => (object) ['name' => $r->description, 'date' => $r->next_date, 'amount' => (float) $r->amount, 'url' => route('recurring.index'), 'auto' => true]);
        $debts = $user->debts()->where('direction', 'payable')->where('balance', '>', 0)->whereNotNull('due_day')->get()
            ->map(function ($d) {
                $due = fn (Carbon $m) => $m->copy()->day(min($d->due_day, $m->daysInMonth));
                $date = $due(today()->startOfMonth());
                $date = $date->lt(today()) ? $due(today()->startOfMonth()->addMonth()) : $date;

                return (object) ['name' => $d->name, 'date' => $date, 'amount' => min((float) $d->minimum_payment, (float) $d->balance), 'url' => route('debts.show', $d), 'auto' => false];
            });

        // Kartu kredit dan paylater tidak punya tanggal tetap, jadi ditampilkan paling atas.
        $bills = app(Ledger::class)->accounts($user)->where('type', 'credit')->where('balance', '<', 0)
            ->map(fn ($a) => (object) ['name' => 'Tagihan '.$a->name, 'date' => null, 'amount' => -$a->balance, 'url' => route('credit.show', $a->id), 'auto' => false]);

        return $bills->concat($items->concat($debts)->filter(fn ($i) => $i->date->lte($limit))->sortBy('date'))->take(6)->values();
    }
}
