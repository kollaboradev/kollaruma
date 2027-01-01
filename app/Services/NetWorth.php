<?php

namespace App\Services;

use App\Models\Asset;
use App\Models\Debt;
use App\Models\Investment;
use App\Models\LedgerAccount;
use App\Models\NetWorthSnapshot;
use App\Models\Household;
use App\Support\Tenant;

class NetWorth
{
    public function __construct(private Ledger $ledger) {}

    /** @return array{accounts:float, investments:float, assets:float, receivables:float, debts:float, net_worth:float} */
    public function current(Household $home): array
    {
        $balances = $this->ledger->accounts($home, true)->pluck('balance');
        $debts = Debt::where('household_id', $home->id)->get();
        $own = LedgerAccount::where('household_id', $home->id)->where('is_system', false)->whereIn('type', ['asset', 'liability'])->get()->groupBy('type')->map(fn ($g) => $g->sum(fn ($a) => $a->balance()));
        $r = [
            'accounts' => $balances->filter(fn ($b) => $b > 0)->sum(),
            'investments' => Investment::where('household_id', $home->id)->get()->sum(fn ($i) => $i->value()),
            'assets' => (float) Asset::where('household_id', $home->id)->whereNull('sold_at')->sum('current_value') + ($own['asset'] ?? 0),
            'receivables' => (float) $debts->where('direction', 'receivable')->sum('balance'),
            // Saldo rekening negatif (kartu kredit/paylater) dihitung sebagai utang.
            'debts' => (float) $debts->where('direction', 'payable')->sum('balance') - $balances->filter(fn ($b) => $b < 0)->sum() + ($own['liability'] ?? 0),
        ];
        $r = array_map(fn ($v) => round($v, 2), $r);
        $r['net_worth'] = round($r['accounts'] + $r['investments'] + $r['assets'] + $r['receivables'] - $r['debts'], 2);

        return $r;
    }

    public function snapshot(Household $home): array
    {
        $now = $this->current($home);
        if (! Tenant::userId() || Tenant::may('accounts.update')) {
            NetWorthSnapshot::updateOrCreate(['household_id' => $home->id, 'period' => today()->startOfMonth()], $now);
        }

        return $now;
    }
}
