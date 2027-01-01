<?php

namespace App\Http\Controllers;

use App\Models\Goal;
use App\Models\GoalEntry;
use App\Services\EmergencyFund;
use App\Services\Ledger;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Http\Request;
use Illuminate\Validation\Rule;
use Illuminate\Validation\ValidationException;

class GoalController extends CrudController
{
    protected string $model = Goal::class;

    protected string $route = 'goals';

    protected string $noun = 'Target';

    public function index(Request $request, Ledger $ledger)
    {
        $user = book();
        $calc = $request->validate([
            'expense' => ['nullable', 'numeric', 'min:0', 'max:999999999999'],
            'stability' => ['nullable', Rule::in(['stable', 'moderate', 'unstable'])],
            'dependants' => ['nullable', 'integer', 'between:0,20'],
        ]);
        // Rata-rata pengeluaran tiga bulan penuh terakhir sebagai isian awal kalkulator.
        $from = today()->startOfMonth()->subMonths(3);
        $average = round($user->transactions()->where('type', 'expense')->where('date', '>=', $from->toDateString())
            ->where('date', '<', today()->startOfMonth()->toDateString())->sum('amount') / 3);
        $expense = (float) ($calc['expense'] ?? $average);
        $stability = $calc['stability'] ?? 'stable';
        $dependants = (int) ($calc['dependants'] ?? 0);
        $months = EmergencyFund::months($stability, $dependants);
        $goals = $user->goals()->withSum('entries', 'amount')->orderBy('type')->orderBy('target_date')->get();
        $liquid = $ledger->accounts($user, true)->pluck('balance')->filter(fn ($b) => $b > 0)->sum();

        return view('goals.index', compact('goals', 'expense', 'stability', 'dependants', 'months', 'liquid') + ['allocated' => (float) $goals->sum('entries_sum_amount')]);
    }

    public function show(string $id)
    {
        $goal = $this->find($id)->load('entries');

        return view('goals.show', ['goal' => $goal, 'saved' => (float) $goal->entries->sum('amount')]);
    }

    protected function fields(?Model $item): array
    {
        $types = ['saving' => 'Tabungan', 'emergency' => 'Dana darurat'];

        return [
            'name' => ['label' => 'Nama target', 'default' => request('type') === 'emergency' ? 'Dana darurat' : null, 'rules' => ['required', 'string', 'max:120']],
            'type' => ['label' => 'Jenis', 'type' => 'select', 'options' => $types, 'default' => request('type') === 'emergency' ? 'emergency' : 'saving', 'rules' => ['required', Rule::in(array_keys($types))]],
            'target_amount' => ['label' => 'Jumlah target', 'type' => 'money', 'default' => is_numeric(request('target')) ? request('target') : null, 'rules' => self::money(true, 0.01)],
            'target_date' => ['label' => 'Tercapai pada', 'type' => 'date', 'rules' => ['nullable', 'date_format:Y-m-d']],
        ];
    }

    protected function done(Model $item, string $verb)
    {
        return redirect()->route('goals.show', $item)->with('status', "Target $verb.");
    }

    public function entry(Request $request, Goal $goal)
    {
        $data = $request->validate([
            'date' => ['required', 'date_format:Y-m-d', 'before_or_equal:today'],
            'amount' => self::money(true, 0.01),
            'kind' => ['required', 'in:add,withdraw'],
            'note' => ['nullable', 'string', 'max:190'],
        ], [], ['date' => 'tanggal', 'amount' => 'jumlah', 'note' => 'catatan']);
        if ($data['kind'] === 'withdraw') {
            if ($data['amount'] > (float) $goal->entries()->sum('amount')) {
                throw ValidationException::withMessages(['amount' => 'Jumlah melebihi dana yang terkumpul.']);
            }
            $data['amount'] *= -1;
        }
        unset($data['kind']);
        $goal->entries()->create($data);

        return back()->with('status', 'Alokasi dicatat.');
    }

    public function unentry(Goal $goal, GoalEntry $entry)
    {
        $entry->delete();

        return back()->with('status', 'Alokasi dihapus.');
    }
}
