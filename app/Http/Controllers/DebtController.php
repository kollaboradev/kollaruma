<?php

namespace App\Http\Controllers;

use App\Models\Debt;
use App\Models\DebtPayment;
use App\Services\Debts;
use App\Support\Labels;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;
use Illuminate\Validation\ValidationException;

class DebtController extends CrudController
{
    protected string $model = Debt::class;

    protected string $route = 'debts';

    protected string $noun = 'Utang/piutang';

    protected ?array $spend = [[['initial_balance']], ['direction' => ['receivable']]];

    public function __construct(private Debts $debts) {}

    public function index(Request $request)
    {
        $extra = (float) ($request->validate(['extra' => ['nullable', 'numeric', 'min:0', 'max:999999999999']])['extra'] ?? 0);
        $all = book()->debts()->orderByDesc('balance')->get()->groupBy('direction');
        $payable = $all->get('payable', collect());

        return view('debts.index', [
            'payable' => $payable,
            'receivable' => $all->get('receivable', collect()),
            'extra' => $extra,
            'plans' => $payable->where('balance', '>', 0)->isEmpty() ? [] : [
                'minimum' => $this->debts->simulate($payable, 'minimum'),
                'snowball' => $this->debts->simulate($payable, 'snowball', $extra),
                'avalanche' => $this->debts->simulate($payable, 'avalanche', $extra),
            ],
        ]);
    }

    public function show(string $id)
    {
        $debt = $this->find($id);

        return view('debts.show', ['debt' => $debt->load('payments.account'), 'accounts' => self::accountOptions(), 'interest' => round($debt->balance * Debts::monthlyRate($debt), 2)]);
    }

    protected function fields(?Model $item): array
    {
        return [
            'direction' => ['label' => 'Catat sebagai', 'type' => 'select', 'options' => Labels::DIRECTION, 'default' => 'payable', 'rules' => ['required', Rule::in(array_keys(Labels::DIRECTION))]],
            'name' => ['label' => 'Nama', 'hint' => 'Misalnya: KPR rumah, Cicilan motor', 'rules' => ['required', 'string', 'max:120']],
            'counterparty' => ['label' => 'Pemberi atau penerima pinjaman', 'rules' => ['nullable', 'string', 'max:120']],
            'type' => ['label' => 'Jenis', 'type' => 'select', 'options' => Labels::DEBT, 'default' => 'personal', 'rules' => ['required', Rule::in(array_keys(Labels::DEBT))]],
            'purpose' => ['label' => 'Tujuan', 'type' => 'select', 'options' => Labels::PURPOSE, 'default' => 'consumptive', 'rules' => ['required', Rule::in(array_keys(Labels::PURPOSE))]],
            'start_date' => ['label' => 'Tanggal mulai', 'type' => 'date', 'default' => today()->toDateString(), 'rules' => ['required', 'date_format:Y-m-d', 'before_or_equal:today']],
            'initial_balance' => ['label' => 'Pokok utang saat ini', 'type' => 'money', 'hint' => 'Sisa pokok ketika mulai dicatat, tanpa bunga.', 'rules' => self::money(true, 0.01)],
            'apr' => ['label' => 'Bunga per tahun (%)', 'type' => 'decimal', 'default' => 0, 'rules' => ['required', 'numeric', 'between:0,999']],
            'minimum_payment' => ['label' => 'Cicilan atau pembayaran minimum per bulan', 'type' => 'money', 'default' => 0, 'rules' => self::money()],
            'due_day' => ['label' => 'Jatuh tempo setiap tanggal', 'type' => 'number', 'rules' => ['nullable', 'integer', 'between:1,31']],
            'tenor_months' => ['label' => 'Lama cicilan (bulan)', 'type' => 'number', 'hint' => 'Dihitung sejak tanggal mulai. Dipakai untuk mengetahui utang yang lunas dalam setahun.', 'rules' => ['nullable', 'integer', 'between:1,600']],
            'account_id' => ['label' => 'Rekening pencairan', 'type' => 'select', 'options' => ['' => 'Tidak mengubah saldo'] + self::accountOptions($item?->account_id), 'hint' => 'Pilih rekening bila uang pinjaman baru masuk (utang) atau keluar (piutang). Kosongkan untuk pinjaman lama.', 'rules' => ['nullable', 'uuid', self::owned('accounts')]],
            'note' => ['label' => 'Catatan', 'rules' => ['nullable', 'string', 'max:190']],
        ];
    }

    protected function persist(Model $item, array $data): Model
    {
        $paid = $item->exists ? (float) $item->payments()->sum('principal') : 0;
        if ($data['initial_balance'] < $paid) {
            throw ValidationException::withMessages(['initial_balance' => 'Pokok tidak boleh lebih kecil dari yang sudah dibayar ('.money($paid).').']);
        }
        if ($paid > 0 && $data['direction'] !== $item->direction) {
            throw ValidationException::withMessages(['direction' => 'Tidak bisa diubah karena sudah ada pembayaran.']);
        }
        $item->fill($data);
        $item->balance ??= $data['initial_balance'];
        $item->save();
        $this->debts->sync($item);

        return $item;
    }

    protected function done(Model $item, string $verb)
    {
        return redirect()->route('debts.show', $item)->with('status', "Catatan $verb.");
    }

    public function pay(Request $request, Debt $debt)
    {
        $data = $request->validate([
            'date' => ['required', 'date_format:Y-m-d', 'before_or_equal:today'],
            'account_id' => ['required', 'uuid', self::owned('accounts')],
            'principal' => self::money(),
            'interest' => self::money(false),
        ], [], ['date' => 'tanggal', 'account_id' => 'rekening', 'principal' => 'pokok', 'interest' => 'bunga']);
        $data['interest'] ??= 0;
        if ($data['principal'] + $data['interest'] <= 0) {
            throw ValidationException::withMessages(['principal' => 'Isi pokok atau bunga yang dibayar.']);
        }
        $this->debts->pay($debt, $data);

        return back()->with('status', 'Pembayaran dicatat.');
    }

    public function unpay(Debt $debt, DebtPayment $payment)
    {
        DB::transaction(function () use ($debt, $payment) {
            $payment->delete();
            $debt->update(['balance' => round($debt->initial_balance - $debt->payments()->sum('principal'), 2)]);
        });

        return back()->with('status', 'Pembayaran dihapus.');
    }
}
