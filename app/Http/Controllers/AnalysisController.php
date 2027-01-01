<?php

namespace App\Http\Controllers;

use App\Models\FinancialProfile;
use App\Models\PlanCheck;
use App\Services\Accounting\Analysis;
use App\Services\Accounting\Journal;
use App\Services\Consultant\Consultant;
use App\Services\Consultant\Narrator;
use App\Services\Depreciation;
use App\Services\Recurring;
use App\Support\Labels;
use Illuminate\Http\Request;
use Illuminate\Validation\Rule;

class AnalysisController extends Controller
{
    public function show(Request $request, Depreciation $depreciation, Recurring $recurring, Narrator $narrator)
    {
        $data = $request->validate(['bulan' => ['nullable', 'in:3,6,12,24'], 'extra' => ['nullable', 'numeric', 'min:0', 'max:999999999999']]);
        $recurring->run(book());
        $depreciation->syncAll(book());
        $journal = new Journal(book());
        $c = new Consultant(book(), $journal);
        $months = (int) ($data['bulan'] ?? 12);
        $extra = (float) ($data['extra'] ?? $c->extra());

        return view('analysis.show', [
            'c' => $c, 'months' => $months, 'returns' => Analysis::months(book(), $months, $journal), 'extra' => $extra, 'payoff' => $c->payoff($extra), 'history' => $c->history(),
            'plan' => $c->advisor->plan($c->missing()), 'done' => $this->done(), 'ai' => $narrator->enabled(), 'story' => $narrator->saved(book(), $c),
        ]);
    }

    /** Centang yang masih berlaku: tiap jangka mulai dari awal lagi setelah harinya lewat. */
    private function done(): array
    {
        return PlanCheck::all()->filter(fn ($p) => $p->done_at->gt(now()->subDays((int) $p->key)))->pluck('key')->all();
    }

    public function check(Request $request)
    {
        $data = $request->validate(['key' => ['required', 'string', 'max:80', 'regex:/^(30|90|365):[a-z0-9-]+$/'], 'done' => ['required', 'boolean']]);
        if ($data['done']) {
            PlanCheck::updateOrCreate(['household_id' => book()->id, 'key' => $data['key']], ['done_at' => now(), 'done_by' => $request->user()->id]);
        } else {
            PlanCheck::where('key', $data['key'])->delete();
        }

        return response()->noContent();
    }

    public function simulate(Request $request)
    {
        $data = $request->validate([
            'spend' => ['nullable', 'numeric', 'between:-999999999999,999999999999'], 'class' => ['nullable', Rule::in(['needs', 'lifestyle'])], 'instalment' => ['nullable', 'numeric', 'between:0,999999999999'],
            'tenor' => ['nullable', 'integer', 'between:1,360'], 'kind' => ['nullable', Rule::in(['consumptive', 'mortgage'])], 'saving' => ['nullable', 'numeric', 'between:0,999999999999'],
        ]);

        return response()->json((new Consultant(book(), new Journal(book())))->whatIf(array_filter($data, fn ($v) => $v !== null)));
    }

    public function explain(Narrator $narrator)
    {
        $c = new Consultant(book(), new Journal(book()));
        $story = $narrator->saved(book(), $c) ?? $narrator->write(book(), $c);

        return $story ? response()->json($story) : response()->json(['message' => 'Penjelasan AI sedang tidak tersedia. Kesimpulan di atas tetap berlaku karena dihitung oleh aplikasi.'], 503);
    }

    public function profile()
    {
        return view('analysis.profile', FinancialProfile::resolve(book()) + ['defaults' => config('analysis.retirement')]);
    }

    public function saveProfile(Request $request)
    {
        $request->merge(['no_debt' => $request->boolean('no_debt'), 'no_invest' => $request->boolean('no_invest')]);
        $percent = ['nullable', 'numeric', 'between:0,30'];
        $data = $request->validate([
            'birth_date' => ['nullable', 'date_format:Y-m-d', 'before:today', 'after:1900-01-01'], 'marital' => ['nullable', Rule::in(array_keys(Labels::MARITAL))], 'dependants' => ['nullable', 'integer', 'between:0,20'],
            'income_type' => ['nullable', Rule::in(array_keys(Labels::INCOME_TYPE))], 'retire_age' => ['nullable', 'integer', 'between:30,90'], 'health' => ['nullable', Rule::in(array_keys(Labels::HEALTH))],
            'life_cover' => ['nullable', 'numeric', 'between:0,999999999999999'], 'no_debt' => ['boolean'], 'no_invest' => ['boolean'],
            'inflation' => $percent, 'return_before' => $percent, 'return_after' => $percent, 'years' => ['nullable', 'integer', 'between:1,50'], 'spending_share' => ['nullable', 'numeric', 'between:10,200'],
        ], [], ['birth_date' => 'tanggal lahir', 'dependants' => 'jumlah tanggungan', 'retire_age' => 'target usia pensiun', 'life_cover' => 'uang pertanggungan', 'inflation' => 'inflasi', 'return_before' => 'imbal hasil sebelum pensiun', 'return_after' => 'imbal hasil saat pensiun', 'years' => 'lama pensiun', 'spending_share' => 'kebutuhan saat pensiun']);
        FinancialProfile::updateOrCreate(['household_id' => book()->id], $data);

        return redirect()->route('analysis')->with('status', 'Data analisa disimpan.');
    }
}
