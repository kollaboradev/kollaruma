<?php

namespace App\Http\Controllers;

use App\Models\Budget;
use Illuminate\Http\Request;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\DB;

class BudgetController extends Controller
{
    public function index(Request $request)
    {
        $request->validate(['month' => ['nullable', 'date_format:Y-m']]);
        $month = $request->input('month') ?: today()->format('Y-m');

        return view('budgets', ['month' => $month, 'rows' => self::rows($month), 'income' => self::rows($month, 'income')]);
    }

    /** Anggaran dan realisasi per kelompok kategori. */
    public static function rows(string $month, string $type = 'expense')
    {
        $user = book();
        $range = month_range($month);
        $budgets = $user->budgets()->whereDate('period', $range[0])->pluck('amount', 'category_id');
        $spent = $user->transactions()->where('type', $type)->whereBetween('date', $range)
            ->groupBy('category_id')->selectRaw('category_id, SUM(amount) AS total')->pluck('total', 'category_id');

        return $user->categories()->where('type', $type)->whereNull('parent_id')->with('children')->orderBy('code')->get()
            ->map(fn ($c) => (object) ['category' => $c, 'budget' => (float) ($budgets[$c->id] ?? 0), 'spent' => (float) $c->children->push($c)->sum(fn ($x) => (float) ($spent[$x->id] ?? 0))])
            ->filter(fn ($r) => ! $r->category->is_archived || $r->budget || $r->spent)->values();
    }

    public function update(Request $request)
    {
        $data = $request->validate([
            'month' => ['required', 'date_format:Y-m'],
            'budget' => ['array'],
            'budget.*' => ['nullable', 'numeric', 'min:0', 'max:999999999999999'],
        ], [], ['budget.*' => 'anggaran']);
        $period = month_range($data['month'])[0];
        $ids = book()->categories()->whereNull('parent_id')->pluck('id')->flip();
        DB::transaction(function () use ($data, $period, $ids) {
            foreach (array_intersect_key($data['budget'] ?? [], $ids->all()) as $id => $amount) {
                $key = ['household_id' => book()->id, 'category_id' => $id, 'period' => $period];
                (float) $amount > 0 ? Budget::updateOrCreate($key, ['amount' => $amount]) : Budget::where($key)->delete();
            }
        });

        return redirect()->route('budgets.index', ['month' => $data['month']])->with('status', 'Anggaran disimpan.');
    }

    /** Salin anggaran bulan sebelumnya ke kategori yang belum diisi. */
    public function copy(Request $request)
    {
        $month = $request->validate(['month' => ['required', 'date_format:Y-m']])['month'];
        $period = month_range($month)[0];
        $user = book();
        $previous = $user->budgets()->whereDate('period', Carbon::parse($period)->subMonth())->get();
        foreach ($previous as $b) {
            Budget::firstOrCreate(['household_id' => $user->id, 'category_id' => $b->category_id, 'period' => $period], ['amount' => $b->amount]);
        }

        return redirect()->route('budgets.index', ['month' => $month])
            ->with('status', $previous->isEmpty() ? 'Bulan sebelumnya belum punya anggaran.' : 'Anggaran bulan sebelumnya disalin.');
    }
}
