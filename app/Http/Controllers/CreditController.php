<?php

namespace App\Http\Controllers;

use App\Models\Account;
use App\Models\CreditPayment;
use App\Services\CreditBills;
use App\Services\Ledger;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;

class CreditController extends Controller
{
    public function show(Account $account, CreditBills $bills, Ledger $ledger)
    {
        abort_if($account->type !== 'credit', 404);

        return view('credit', [
            'account' => $account,
            'bill' => $bills->of($account),
            'payments' => CreditPayment::where('account_id', $account->id)->with(['fromAccount', 'transaction'])->orderByDesc('date')->orderByDesc('id')->get(),
            'accounts' => $ledger->accounts(book())->where('type', '!=', 'credit'),
        ]);
    }

    public function pay(Request $request, Account $account, CreditBills $bills)
    {
        abort_if($account->type !== 'credit', 404);
        $data = $request->validate([
            'transaction_id' => ['nullable', 'uuid', Rule::exists('transactions', 'id')->where('household_id', book()->id)->where('account_id', $account->id)],
            'paid' => ['required', 'numeric', 'min:0.01', 'max:999999999999999'],
            'principal' => ['nullable', 'numeric', 'min:0', 'max:999999999999999'],
            'account_id' => ['required', 'uuid', Rule::exists('accounts', 'id')->where('household_id', book()->id)->where('private_to', $account->private_to)->whereNot('type', 'credit')],
            'date' => ['required', 'date_format:Y-m-d', 'before_or_equal:today'],
            'note' => ['nullable', 'string', 'max:190'],
        ], [], ['transaction_id' => 'belanja', 'paid' => 'jumlah dibayar', 'principal' => 'harga belanja yang dilunasi', 'account_id' => 'rekening', 'date' => 'tanggal', 'note' => 'catatan']);
        // Isian kosong berarti hitung sendiri: pokok sebesar tagihannya, selebihnya bunga.
        $payment = $bills->pay(book(), $account, ['from_account_id' => $data['account_id']] + $data);

        return redirect()->route('credit.show', $account)->with('status', $payment->interest > 0 ? 'Pembayaran dicatat. '.money($payment->interest).' masuk beban bunga paylater.' : 'Pembayaran dicatat.');
    }

    public function unpay(Account $account, CreditPayment $payment)
    {
        abort_if($payment->account_id !== $account->id, 404);
        DB::transaction(fn () => $payment->delete());

        return back()->with('status', 'Pembayaran dihapus.');
    }
}
