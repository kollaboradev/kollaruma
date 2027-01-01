<?php

namespace App\Http\Controllers;

use App\Models\Asset;
use App\Models\Debt;
use App\Models\InvestmentTrade;
use App\Models\LedgerAccount;
use App\Models\Transaction;
use App\Services\Accounting\Coa;
use App\Services\Accounting\Journal;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;

/** Bagan akun yang bisa diubah, dan pengisian saldo awal. */
class ChartController extends Controller
{
    public function index(Request $request)
    {
        // Setelah mengubah kategori atau rekening dari sini, kembali ke sini lagi.
        $request->session()->put('from_coa', true);
        $journal = new Journal(book());
        $visible = $journal->visible();

        return view('coa.index', ['coa' => $journal->coa, 'accounts' => $visible, 'removed' => array_diff_key($journal->coa->accounts, $visible), 'balances' => $journal->balances(null, today()->toDateString())]);
    }

    public function edit(string $code)
    {
        $account = $this->fixed($code);
        $journal = new Journal(book());

        return view('coa.edit', ['account' => $account, 'original' => Coa::fixedName($code), 'locked' => $journal->locked($code)] + $this->openings($account));
    }

    public function update(Request $request, string $code)
    {
        $account = $this->fixed($code);
        $data = $request->validate(['name' => ['nullable', 'string', 'max:80'], 'new' => self::AMOUNT] + self::OPENING, [], ['name' => 'nama akun', 'new' => 'saldo awal'] + self::OPENING_NAMES);
        $name = trim($data['name'] ?? '');
        DB::transaction(function () use ($data, $name, $code, $account) {
            if ($name === '' || $name === Coa::fixedName($code)) {
                LedgerAccount::where('code', $code)->where('is_system', true)->delete();
            } else {
                LedgerAccount::updateOrCreate(['household_id' => book()->id, 'code' => $code], ['name' => $name, 'type' => $account->type, 'section' => $account->section, 'is_system' => true]);
            }
            $this->fill($data);
            // Kelompok yang belum punya rekening: saldo awalnya menjadi rekening pertama.
            $type = array_search($code, Coa::ACCOUNT_GROUP);
            if ($type && (float) ($data['new'] ?? 0) && ! book()->accounts()->where('type', $type)->exists()) {
                $label = $name ?: $account->name;
                $free = book()->accounts()->where('name', $label)->exists() ? "$label 1" : $label;
                book()->accounts()->create(['name' => $free, 'type' => $type, 'opening_balance' => $type === 'credit' ? 0.0 - $data['new'] : $data['new']]);
            }
        });

        return redirect()->route('coa.index')->with('status', "Akun $code disimpan.");
    }

    public function destroy(string $code)
    {
        $account = $this->fixed($code);
        if ($why = (new Journal(book()))->locked($code)) {
            return back()->withErrors(['delete' => $why]);
        }
        LedgerAccount::updateOrCreate(['household_id' => book()->id, 'code' => $code], ['name' => $account->name, 'type' => $account->type, 'section' => $account->section, 'is_system' => true, 'is_hidden' => true]);

        return redirect()->route('coa.index')->with('status', "Akun $code {$account->name} dihapus.");
    }

    public function restore(string $code)
    {
        $account = $this->fixed($code);
        $row = LedgerAccount::where('code', $code)->where('is_system', true);
        $account->name === Coa::fixedName($code) ? $row->delete() : $row->update(['is_hidden' => false]);

        return back()->with('status', "Akun $code {$account->name} dikembalikan.");
    }

    private function fixed(string $code): object
    {
        abort_unless(Coa::fixedName($code), 404);

        return (new Coa(book()))->accounts[$code];
    }

    /** Pembentuk saldo awal sebuah akun bawaan: rekening dan rincian bisa langsung diisi, sisanya lewat datanya. */
    private function openings(object $account): array
    {
        $code = $account->code;
        $type = array_search($code, Coa::ACCOUNT_GROUP);
        $row = fn ($name, $value, $url) => (object) ['name' => $name, 'value' => round((float) $value, 2), 'url' => $url];
        $items = collect();
        $add = null;
        if ($kind = array_search($code, Coa::ASSET)) {
            $items = Asset::where('type', $kind)->whereNull('account_id')->get()->map(fn ($a) => $row($a->name, $a->cost, route('assets.edit', $a->id)));
            $add = [route('assets.create'), 'Tambah aset'];
        } elseif ($kind = array_search($code, Coa::INVESTMENT)) {
            $items = InvestmentTrade::whereNull('account_id')->where('side', 'buy')->whereHas('investment', fn ($q) => $q->where('type', $kind))->with('investment')->get()->map(fn ($t) => $row($t->investment->name, $t->quantity * $t->price + $t->fee, route('investments.show', $t->investment_id)));
            $add = [route('investments.create'), 'Tambah investasi'];
        } elseif ($code === Coa::RECEIVABLE || in_array($code, Coa::DEBT)) {
            $kind = array_search($code, Coa::DEBT);
            $items = Debt::whereNull('account_id')->where('direction', $kind ? 'payable' : 'receivable')->when($kind, fn ($q) => $q->where('type', $kind))->get()->map(fn ($d) => $row($d->name, $d->initial_balance, route('debts.edit', $d->id)));
            $add = [route('debts.create'), $kind ? 'Tambah utang' : 'Tambah piutang'];
        }

        return [
            'group' => $type,
            'accounts' => $type ? book()->accounts()->where('type', $type)->orderBy('name')->get() : collect(),
            'ledger' => LedgerAccount::where('is_system', false)->where('parent_code', $code)->orderBy('code')->get(),
            'items' => $items, 'add' => $add,
        ];
    }

    private const AMOUNT = ['nullable', 'numeric', 'between:-999999999999999,999999999999999'];

    private const OPENING = ['accounts' => ['array'], 'accounts.*' => self::AMOUNT, 'ledger' => ['array'], 'ledger.*' => self::AMOUNT];

    private const OPENING_NAMES = ['accounts.*' => 'saldo rekening', 'ledger.*' => 'saldo akun'];

    /** Simpan saldo awal rekening dan akun buatan sendiri yang dikirim formulir. */
    private function fill(array $data): void
    {
        foreach (book()->accounts()->get() as $a) {
            if (array_key_exists($a->id, $data['accounts'] ?? [])) {
                $v = (float) $data['accounts'][$a->id];
                // Tagihan kartu kredit dan paylater diisi positif, disimpan sebagai saldo minus.
                $a->update(['opening_balance' => $a->type === 'credit' ? 0.0 - $v : $v]);
            }
        }
        foreach (LedgerAccount::where('is_system', false)->get() as $a) {
            if (array_key_exists($a->id, $data['ledger'] ?? [])) {
                $a->update(['opening_balance' => (float) $data['ledger'][$a->id]]);
            }
        }
    }

    public function opening()
    {
        $cash = Transaction::query()->min('date');

        return view('coa.opening', [
            'date' => book()->openingDate()?->toDateString() ?? min(array_filter([$cash ? substr($cash, 0, 10) : null, book()->accounts()->min('created_at') ? substr(book()->accounts()->min('created_at'), 0, 10) : null, today()->toDateString()])),
            'latest' => $cash ? substr($cash, 0, 10) : today()->toDateString(),
            'accounts' => book()->accounts()->orderBy('type')->orderBy('name')->get(),
            'ledger' => LedgerAccount::where('is_system', false)->orderBy('code')->get(),
            // Yang sudah dimiliki sebelum mencatat diisi di menunya masing-masing, tetapi ikut membentuk modal awal.
            'owned' => [
                'Aset tetap' => [(float) Asset::whereNull('account_id')->sum('cost'), 'assets.create', 'Tambah aset'],
                'Investasi' => [round((float) InvestmentTrade::whereNull('account_id')->where('side', 'buy')->whereHas('investment')->sum(DB::raw('quantity * price + fee')), 2), 'investments.create', 'Tambah investasi'],
                'Piutang' => [(float) Debt::whereNull('account_id')->where('direction', 'receivable')->sum('initial_balance'), 'debts.create', 'Tambah piutang'],
                'Utang' => [-(float) Debt::whereNull('account_id')->where('direction', 'payable')->sum('initial_balance'), 'debts.create', 'Tambah utang'],
            ],
        ]);
    }

    public function saveOpening(Request $request)
    {
        $first = Transaction::query()->min('date');
        $data = $request->validate([
            'date' => ['required', 'date_format:Y-m-d', 'before_or_equal:'.($first ? substr($first, 0, 10) : 'today')],
        ] + self::OPENING, ['date.before_or_equal' => 'Tanggal saldo awal tidak boleh sesudah transaksi pertama.'], ['date' => 'tanggal saldo awal'] + self::OPENING_NAMES);
        DB::transaction(function () use ($data) {
            book()->setOpeningDate($data['date']);
            $this->fill($data);
        });

        return back()->with('status', 'Saldo awal disimpan.');
    }
}
