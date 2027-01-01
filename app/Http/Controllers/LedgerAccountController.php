<?php

namespace App\Http\Controllers;

use App\Models\LedgerAccount;
use App\Models\Transaction;
use App\Services\Accounting\Coa;
use App\Services\Ledger;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Http\Request;
use Illuminate\Validation\Rule;
use Illuminate\Validation\ValidationException;

/** Akun aset, liabilitas, dan ekuitas di luar bawaan, misalnya uang muka, titipan, atau prive. */
class LedgerAccountController extends CrudController
{
    protected string $model = LedgerAccount::class;

    protected string $route = 'ledger';

    protected string $noun = 'Akun';

    public function index()
    {
        return redirect()->route('coa.index');
    }

    public function show(string $id, Ledger $ledger)
    {
        $item = $this->find($id);

        return view('coa.show', ['item' => $item, 'moves' => $item->ledger()->with(['account', 'creator'])->orderByDesc('date')->orderByDesc('id')->get(), 'accounts' => $ledger->accounts(book())]);
    }

    public function move(Request $request, LedgerAccount $ledger, Ledger $books)
    {
        abort_if($ledger->is_system, 404);
        $data = $request->validate([
            'type' => ['required', Rule::in(['capital_in', 'capital_out'])],
            'amount' => self::money(true, 0.01),
            'account_id' => ['required', 'uuid', self::owned('accounts')],
            'date' => ['required', 'date_format:Y-m-d', 'before_or_equal:today'],
            'description' => ['nullable', 'string', 'max:190'],
        ], [], ['amount' => 'jumlah', 'account_id' => 'rekening', 'date' => 'tanggal', 'description' => 'keterangan']);
        $books->post($ledger, book()->id, $data['type'], $data['account_id'], (float) $data['amount'], $data['date'], ($data['description'] ?? '') ?: $ledger->name);

        return back()->with('status', 'Mutasi dicatat.');
    }

    public function unmove(LedgerAccount $ledger, Transaction $transaction)
    {
        abort_unless($transaction->source_type === 'ledger_account' && $transaction->source_id === $ledger->id, 404);
        $transaction->delete();

        return back()->with('status', 'Mutasi dihapus.');
    }

    protected function find(string $id): Model
    {
        return LedgerAccount::where('is_system', false)->findOrFail($id);
    }

    protected function fields(?Model $item): array
    {
        $coa = new Coa(book());
        $places = [];
        foreach (Coa::SECTION_START as $section => [$type]) {
            $places["s:$section"] = $section;
            foreach ($coa->accounts as $a) {
                if ($a->section === $section && $a->type === $type && ! $a->parent && empty($a->hidden) && $coa->canHaveChild($a->code)) {
                    $places["p:{$a->code}"] = "Rincian dari {$a->code} {$a->name}";
                }
            }
        }

        return [
            'name' => ['label' => 'Nama akun', 'hint' => 'Misalnya: Uang muka sewa, Titipan arisan, Prive', 'rules' => ['required', 'string', 'max:80']],
            // Kelompok menentukan jenis akun, jadi tetap setelah dibuat.
            ...($item ? [] : ['place' => ['label' => 'Letak akun', 'type' => 'select', 'options' => $places, 'default' => isset($places[request('letak')]) ? request('letak') : 's:Aset lancar', 'rules' => ['required', Rule::in(array_keys($places))]]]),
            'code' => ['label' => 'Kode akun', 'hint' => $item ? null : 'Kosongkan supaya kode dibuat otomatis.', 'rules' => [$item ? 'required' : 'nullable', 'string', 'max:10']],
            'opening_balance' => ['label' => 'Saldo awal', 'type' => 'money', 'default' => 0, 'hint' => 'Saldo sebelum mulai mencatat di aplikasi ini.', 'rules' => ['required', 'numeric', 'between:-999999999999999,999999999999999']],
        ];
    }

    protected function persist(Model $item, array $data): Model
    {
        $coa = new Coa(book());
        if (! $item->exists) {
            [$kind, $at] = explode(':', $data['place'], 2);
            $parent = $kind === 'p' ? $coa->accounts[$at] : null;
            $data['section'] = $parent->section ?? $at;
            $data['type'] = Coa::SECTION_START[$data['section']][0];
            $data['parent_code'] = $parent?->code;
            $data['code'] = $data['code'] ?? $coa->nextCode($data['section'], $parent?->code);
            unset($data['place']);
        }
        $data['code'] = trim($data['code']);
        if ($data['code'] !== $item->code && $why = $coa->codeError($data['code'], $data['type'] ?? $item->type)) {
            throw ValidationException::withMessages(['code' => $why]);
        }
        if ($item->exists && $data['code'] !== $item->code) {
            LedgerAccount::where('parent_code', $item->code)->update(['parent_code' => $data['code']]);
        }

        return parent::persist($item, $data);
    }

    protected function blocked(Model $item): ?string
    {
        return match (true) {
            LedgerAccount::where('parent_code', $item->code)->exists() => 'Akun ini masih punya rincian. Hapus rinciannya dahulu.',
            $item->ledger()->exists() => 'Akun ini sudah punya mutasi. Hapus mutasinya dahulu.',
            default => null,
        };
    }

    protected function done(Model $item, string $verb)
    {
        return redirect()->route('ledger.show', $item)->with('status', "Akun $verb.");
    }
}
