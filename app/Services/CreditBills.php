<?php

namespace App\Services;

use App\Models\Account;
use App\Models\CreditPayment;
use App\Models\Transaction;
use App\Models\Household;
use Illuminate\Support\Collection;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;

/** Tagihan kartu kredit dan paylater: harga belanja, yang sudah dibayar, sisa, dan bunganya. */
class CreditBills
{
    public function __construct(private Ledger $ledger) {}

    /**
     * Tiap belanja beserta sisa tagihannya. Pembayaran untuk belanja tertentu dihitung lebih dulu,
     * sisanya (termasuk transfer biasa ke rekening ini) melunasi tagihan paling lama.
     *
     * @return array{items:Collection, total:float, loose_interest:float}
     */
    public function of(Account $account, ?string $to = null): array
    {
        $until = fn ($q) => $to ? $q->whereDate('date', '<=', $to) : $q;
        $all = $until(Transaction::where(fn ($q) => $q->where('account_id', $account->id)->orWhere('to_account_id', $account->id)))->with('category')->orderBy('date')->orderBy('id')->get();
        $payments = $until(CreditPayment::where('account_id', $account->id))->get();
        $opening = (float) $account->opening_balance;
        $items = collect($opening < 0 ? [(object) ['tx' => null, 'date' => null, 'name' => 'Tagihan awal', 'amount' => -$opening]] : []);
        $pool = max(0, $opening);
        foreach ($all as $t) {
            if ($t->to_account_id === $account->id || in_array($t->type, ['income', 'capital_in'])) {
                $pool += (float) $t->amount;
            } else {
                $items->push((object) ['tx' => $t, 'date' => $t->date->toDateString(), 'name' => $t->description ?: ($t->category?->name ?? 'Belanja'), 'amount' => (float) $t->amount]);
            }
        }
        foreach ($items as $i) {
            $own = $i->tx ? $payments->where('transaction_id', $i->tx->id) : collect();
            $i->principal = min($i->amount, (float) $own->sum('principal'));
            $i->interest = round((float) $own->sum('interest'), 2);
            $pool -= $i->principal;
        }
        foreach ($items as $i) {
            $part = min(max(0, $pool), $i->amount - $i->principal);
            $i->principal = round($i->principal + $part, 2);
            $i->left = round($i->amount - $i->principal, 2);
            $pool -= $part;
        }

        return ['items' => $items, 'total' => round($items->sum('left'), 2), 'loose_interest' => round((float) $payments->sum('interest') - $items->sum('interest'), 2)];
    }

    /** Sisa tagihan tiap belanja yang memakai kartu kredit atau paylater: id transaksi => sisa. */
    public function due(Household $home): array
    {
        $due = [];
        foreach (Account::where('household_id', $home->id)->where('type', 'credit')->get() as $account) {
            foreach ($this->of($account)['items'] as $i) {
                if ($i->tx) {
                    $due[$i->tx->id] = $i->left;
                }
            }
        }

        return $due;
    }

    /** $data: date, from_account_id, transaction_id?, paid, principal?, note? */
    public function pay(Household $home, Account $account, array $data): CreditPayment
    {
        return DB::transaction(function () use ($home, $account, $data) {
            $bill = $this->of($account);
            $target = ($data['transaction_id'] ?? null) ? $bill['items']->first(fn ($i) => $i->tx?->id === $data['transaction_id']) : null;
            $left = $target ? $target->left : $bill['total'];
            if ($left <= 0) {
                throw ValidationException::withMessages(['transaction_id' => 'Tagihan ini sudah lunas.']);
            }
            $paid = round((float) $data['paid'], 2);
            $principal = isset($data['principal']) ? round((float) $data['principal'], 2) : min($paid, $left);
            if ($principal > $left) {
                throw ValidationException::withMessages(['principal' => 'Harga belanja yang dilunasi melebihi sisa '.money($left).'.']);
            }
            if ($principal > $paid) {
                throw ValidationException::withMessages(['principal' => 'Harga belanja yang dilunasi tidak boleh melebihi uang yang dibayar.']);
            }
            $payment = CreditPayment::create([
                'household_id' => $home->id, 'account_id' => $account->id, 'from_account_id' => $data['from_account_id'], 'transaction_id' => $target?->tx->id,
                'date' => $data['date'], 'principal' => $principal, 'interest' => round($paid - $principal, 2), 'note' => $data['note'] ?? null,
            ]);
            $label = $target ? "{$account->name}: {$target->name}" : $account->name;
            if ($principal > 0) {
                $payment->ledger()->create(['household_id' => $home->id, 'type' => 'transfer', 'account_id' => $payment->from_account_id, 'to_account_id' => $account->id, 'amount' => $principal, 'date' => $payment->date, 'description' => mb_substr("Bayar $label", 0, 190)]);
            }
            $this->ledger->post($payment, $home->id, 'expense', $payment->from_account_id, (float) $payment->interest, $payment->date, "Bunga $label", 'paylater_interest');

            return $payment;
        });
    }
}
