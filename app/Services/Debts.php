<?php

namespace App\Services;

use App\Models\Debt;
use App\Models\DebtPayment;
use App\Services\Consultant\Payoff;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;

class Debts
{
    public function __construct(private Ledger $ledger) {}

    /** Hitung ulang sisa pokok dan catat dana yang diterima/dikeluarkan saat utang dibuat. */
    public function sync(Debt $debt): void
    {
        $debt->update(['balance' => round($debt->initial_balance - $debt->payments()->sum('principal'), 2)]);
        $debt->ledger()->delete();
        if ($debt->account_id) {
            $this->ledger->post($debt, $debt->household_id, $debt->direction === 'payable' ? 'capital_in' : 'capital_out',
                $debt->account_id, (float) $debt->initial_balance, $debt->start_date, $debt->name);
        }
    }

    public function pay(Debt $debt, array $data): DebtPayment
    {
        return DB::transaction(function () use ($debt, $data) {
            $debt = Debt::lockForUpdate()->findOrFail($debt->id);
            $principal = round((float) $data['principal'], 2);
            if ($principal > (float) $debt->balance) {
                throw ValidationException::withMessages(['principal' => 'Pokok melebihi sisa '.money($debt->balance).'.']);
            }
            $payment = $debt->payments()->create(['interest' => 0, ...$data]);
            $payable = $debt->direction === 'payable';
            $this->ledger->post($payment, $debt->household_id, $payable ? 'capital_out' : 'capital_in', $payment->account_id, $principal, $payment->date, "Pokok: {$debt->name}");
            $this->ledger->post($payment, $debt->household_id, $payable ? 'expense' : 'income', $payment->account_id, (float) $payment->interest, $payment->date, "Bunga: {$debt->name}", $payable ? 'debt_interest' : 'interest_income');
            $debt->update(['balance' => round($debt->balance - $principal, 2)]);

            return $payment;
        });
    }

    public static function monthlyRate(Debt $debt): float
    {
        return Payoff::rate(['type' => $debt->type, 'apr' => (float) $debt->apr]);
    }

    /**
     * Simulasi pelunasan. $strategy: minimum | snowball | avalanche.
     *
     * @return array{months:?int, interest:float, order:array<string,int>}
     */
    public function simulate(iterable $debts, string $strategy, float $extra = 0): array
    {
        return Payoff::simulate(collect($debts)->map(fn ($d) => ['name' => $d->name, 'type' => $d->type, 'balance' => (float) $d->balance, 'apr' => (float) $d->apr, 'pay' => (float) $d->minimum_payment])->values()->all(), $strategy, $extra);
    }
}
