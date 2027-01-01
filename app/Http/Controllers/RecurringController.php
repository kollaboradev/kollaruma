<?php

namespace App\Http\Controllers;

use App\Models\RecurringTransaction;
use App\Services\Recurring;
use App\Support\Labels;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Validation\Rule;

class RecurringController extends CrudController
{
    protected string $model = RecurringTransaction::class;

    protected string $route = 'recurring';

    protected string $noun = 'Transaksi rutin';

    public function __construct(private Recurring $service) {}

    public function index()
    {
        return view('recurring', ['items' => book()->recurring()->with(['account', 'toAccount', 'category'])->orderByDesc('is_active')->orderBy('next_date')->get()]);
    }

    protected function fields(?Model $item): array
    {
        $user = book();
        $type = request('type', $item?->type);
        $types = array_intersect_key(Labels::TRANSACTION, array_flip(['expense', 'income', 'transfer']));
        $categories = $user->categories()->where('is_archived', false)->with('parent')->orderByDesc('type')->orderBy('code')->get();
        // Jadwal yang sudah berjalan hanya boleh diganti dengan jadwal baru mulai hari ini.
        $sameStart = $item && request('start_date') === $item->start_date->toDateString() && request('frequency') === $item->frequency;

        return [
            'type' => ['label' => 'Jenis', 'type' => 'select', 'options' => $types, 'default' => 'expense', 'rules' => ['required', Rule::in(array_keys($types))]],
            'description' => ['label' => 'Nama', 'hint' => 'Misalnya: Gaji, Listrik, Internet rumah', 'rules' => ['required', 'string', 'max:190']],
            'amount' => ['label' => 'Jumlah', 'type' => 'money', 'rules' => self::money(true, 0.01)],
            'account_id' => ['label' => 'Rekening', 'type' => 'select', 'options' => self::accountOptions($item?->account_id), 'rules' => ['required', 'uuid', self::owned('accounts')]],
            'to_account_id' => ['label' => 'Ke rekening', 'type' => 'select', 'options' => ['' => 'Pilih rekening'] + self::accountOptions($item?->to_account_id), 'show' => "f.type === 'transfer'", 'rules' => ['nullable', 'required_if:type,transfer', 'uuid', 'different:account_id', self::owned('accounts')]],
            'category_id' => ['label' => 'Kategori', 'type' => 'select', 'options' => ['' => 'Pilih kategori'] + $categories->mapWithKeys(fn ($c) => [$c->id => ($c->parent ? $c->parent->name.': ' : '').$c->name.($c->type === 'income' ? ' (pemasukan)' : '')])->all(), 'show' => "f.type !== 'transfer'", 'rules' => ['nullable', 'required_unless:type,transfer', 'uuid', self::owned('categories')->where('type', $type === 'income' ? 'income' : 'expense')]],
            'beneficiary_id' => ['label' => 'Peruntukan', 'type' => 'select', 'options' => ['' => 'Tidak ditentukan'] + $user->beneficiaries()->pluck('name', 'id')->all(), 'show' => "f.type !== 'transfer'", 'rules' => ['nullable', 'uuid', self::owned('beneficiaries')]],
            'frequency' => ['label' => 'Berulang', 'type' => 'select', 'options' => Labels::FREQUENCY, 'default' => 'monthly', 'rules' => ['required', Rule::in(array_keys(Labels::FREQUENCY))]],
            'start_date' => ['label' => 'Mulai tanggal', 'type' => 'date', 'default' => today()->toDateString(), 'rules' => ['required', 'date_format:Y-m-d', ...($sameStart ? [] : ['after_or_equal:today'])]],
            'end_date' => ['label' => 'Berakhir tanggal', 'type' => 'date', 'hint' => 'Kosongkan bila tidak ada batas.', 'rules' => ['nullable', 'date_format:Y-m-d', 'after_or_equal:start_date']],
        ];
    }

    protected function persist(Model $item, array $data): Model
    {
        if ($data['type'] === 'transfer') {
            $data['category_id'] = $data['beneficiary_id'] = null;
        } else {
            $data['to_account_id'] = null;
        }
        $item->fill($data);
        if (! $item->exists || $item->isDirty(['start_date', 'frequency'])) {
            $item->fill(['runs' => 0, 'next_date' => $data['start_date']]);
        }
        $item->save();
        $this->service->run(book());

        return $item;
    }

    public function toggle(RecurringTransaction $recurring)
    {
        $recurring->is_active ? $recurring->update(['is_active' => false]) : $this->service->resume($recurring);
        $this->service->run(book());

        return back()->with('status', $recurring->is_active ? 'Transaksi rutin dilanjutkan.' : 'Transaksi rutin dijeda.');
    }
}
