<?php

namespace App\Http\Controllers;

use App\Models\Transaction;
use App\Services\CreditBills;
use App\Services\Ledger;
use App\Support\Labels;
use App\Support\Tenant;
use Illuminate\Http\Request;
use Illuminate\Validation\Rule;

class TransactionController extends Controller
{
    public function index(Request $request, CreditBills $bills)
    {
        $filter = $this->filter($request);
        $query = $this->query($filter);
        $sums = (clone $query)->reorder()->groupBy('type')->selectRaw('type, SUM(amount) AS total')->pluck('total', 'type');

        return view('transactions.index', [
            'filter' => $filter,
            'due' => $bills->due(book()),
            'transactions' => $query->paginate(50)->withQueryString(),
            'income' => (float) ($sums['income'] ?? 0),
            'expense' => (float) ($sums['expense'] ?? 0),
            'accounts' => book()->accounts()->orderBy('name')->pluck('name', 'id'),
            'categories' => book()->categories()->orderBy('code')->get(),
            'beneficiaries' => book()->beneficiaries()->orderBy('name')->pluck('name', 'id'),
            'people' => book()->memberships()->with('profile')->get()->pluck('profile.name', 'user_id'),
        ]);
    }

    public function store(Request $request, Ledger $ledger)
    {
        $tx = $ledger->save(book(), $this->validated($request));
        if ($tx->type === 'expense' && $tx->account->type === 'credit') {
            return back()->with('status', "Dicatat sebagai tagihan {$tx->account->name}.")->with('pay', route('credit.show', [$tx->account_id, 'belanja' => $tx->id]).'#bayar');
        }

        return back()->with('status', 'Transaksi dicatat.');
    }

    public function edit(Transaction $transaction, CreditBills $bills)
    {
        abort_if($transaction->isDerived(), 404);

        return view('transactions.edit', ['tx' => $transaction, 'left' => $bills->due(book())[$transaction->id] ?? null]);
    }

    public function update(Request $request, Transaction $transaction, Ledger $ledger)
    {
        abort_if($transaction->isDerived(), 404);
        $ledger->save(book(), $this->validated($request), $transaction);

        return redirect()->route('transactions.index', ['month' => $transaction->date->format('Y-m')])->with('status', 'Transaksi disimpan.');
    }

    public function destroy(Transaction $transaction, Ledger $ledger)
    {
        abort_if($transaction->isDerived() && ! $transaction->isPrivateTransfer(), 404);
        $transaction->isPrivateTransfer() ? $ledger->removePrivateTransfer($transaction) : $transaction->delete();

        return redirect()->route('transactions.index')->with('status', 'Transaksi dihapus.');
    }

    public function export(Request $request)
    {
        $filter = $this->filter($request);
        $query = $this->query($filter);
        // Sel yang diawali =, +, - atau @ bisa dijalankan sebagai rumus oleh Excel.
        $safe = fn (?string $s) => $s !== null && preg_match('/^[=+\-@\t\r]/', $s) ? "'".$s : (string) $s;

        return response()->streamDownload(function () use ($query, $safe) {
            $out = fopen('php://output', 'w');
            fwrite($out, "\xEF\xBB\xBF");
            fputcsv($out, ['Tanggal', 'Jenis', 'Rekening', 'Ke rekening', 'Kategori', 'Peruntukan', 'Keterangan', 'Jumlah', 'Dicatat oleh'], escape: '');
            foreach ($query->lazy(500) as $t) {
                fputcsv($out, [
                    $t->date->format('Y-m-d'), Labels::TRANSACTION[$t->type], $safe($t->account->name), $safe($t->toAccount?->name),
                    $safe($t->category?->name), $safe($t->beneficiary?->name), $safe($t->description), $t->amount, $safe($t->creator?->name),
                ], escape: '');
            }
            fclose($out);
        }, 'transaksi-'.($filter['month'] ?: 'semua').'.csv', ['Content-Type' => 'text/csv; charset=UTF-8']);
    }

    private function filter(Request $request): array
    {
        $data = $request->validate([
            'month' => ['nullable', 'date_format:Y-m'],
            'type' => ['nullable', Rule::in(array_keys(Labels::TRANSACTION))],
            'account' => ['nullable', 'uuid'],
            'category' => ['nullable', 'uuid'],
            'beneficiary' => ['nullable', 'uuid'],
            'by' => ['nullable', 'uuid'],
            'q' => ['nullable', 'string', 'max:100'],
        ]);

        return $data + ['month' => $request->has('month') ? null : today()->format('Y-m'), 'type' => null, 'account' => null, 'category' => null, 'beneficiary' => null, 'by' => null, 'q' => null];
    }

    private function query(array $f)
    {
        return Transaction::with(['account', 'toAccount', 'category', 'beneficiary', 'creator'])
            ->when($f['month'], fn ($q, $m) => $q->whereBetween('date', month_range($m)))
            ->when($f['type'], fn ($q, $v) => $q->where('type', $v))
            ->when($f['account'], fn ($q, $v) => $q->where(fn ($q) => $q->where('account_id', $v)->orWhere('to_account_id', $v)))
            ->when($f['category'], fn ($q, $v) => $q->whereIn('category_id', book()->categories()->where(fn ($q) => $q->where('id', $v)->orWhere('parent_id', $v))->select('id')))
            ->when($f['beneficiary'], fn ($q, $v) => $q->where('beneficiary_id', $v))
            ->when($f['by'], fn ($q, $v) => $q->where('created_by', $v))
            ->when($f['q'], fn ($q, $v) => $q->where('description', 'ilike', '%'.addcslashes($v, '%_\\').'%'))
            ->orderByDesc('date')->orderByDesc('id');
    }

    private function validated(Request $request): array
    {
        $owned = fn (string $table) => Rule::exists($table, 'id')->where('household_id', book()->id);
        $here = $owned('accounts')->where('private_to', Tenant::privateTo());
        // Transfer baru boleh menuju pembukuan lain yang terlihat oleh pengguna ini, misalnya rekening pribadinya.
        $there = $request->isMethod('post') ? $owned('accounts') : $here;
        $type = $request->input('type');

        return $request->validate([
            'type' => ['required', Rule::in(['expense', 'income', 'transfer'])],
            'amount' => ['required', 'numeric', 'min:0.01', 'max:999999999999999'],
            'date' => ['required', 'date_format:Y-m-d', 'before_or_equal:today'],
            'account_id' => ['required', 'uuid', $here],
            'to_account_id' => ['nullable', 'required_if:type,transfer', 'uuid', 'different:account_id', $there],
            'category_id' => ['nullable', 'required_unless:type,transfer', 'uuid', $owned('categories')->where('type', $type === 'income' ? 'income' : 'expense')],
            'beneficiary_id' => ['nullable', 'uuid', $owned('beneficiaries')],
            'fee' => ['nullable', 'numeric', 'min:0', 'max:999999999999'],
            'description' => ['nullable', 'string', 'max:190'],
        ], ['date.before_or_equal' => 'Tanggal tidak boleh di masa depan. Pakai transaksi rutin untuk yang akan datang.'], [
            'amount' => 'jumlah', 'date' => 'tanggal', 'account_id' => 'rekening', 'to_account_id' => 'rekening tujuan',
            'category_id' => 'kategori', 'fee' => 'biaya admin', 'description' => 'keterangan',
        ]);
    }
}
