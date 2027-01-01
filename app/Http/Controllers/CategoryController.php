<?php

namespace App\Http\Controllers;

use App\Models\Budget;
use App\Models\Category;
use App\Services\Accounting\Coa;
use App\Support\Labels;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;
use Illuminate\Validation\ValidationException;

class CategoryController extends CrudController
{
    protected string $model = Category::class;

    protected string $route = 'categories';

    protected string $noun = 'Kategori';

    public function index()
    {
        session()->forget('from_coa');

        return view('categories', [
            'groups' => book()->categories()->whereNull('parent_id')->with('children')->orderBy('code')->get()->groupBy('type'),
            'beneficiaries' => book()->beneficiaries()->orderBy('is_archived')->orderBy('id')->get(),
        ]);
    }

    protected function home(): string
    {
        return session('from_coa') ? route('coa.index') : parent::home();
    }

    protected function fields(?Model $item): array
    {
        $type = $item?->type ?? request('type', 'expense');
        $parentId = $item ? $item->parent_id : request('parent_id');
        $parents = book()->categories()->whereNull('parent_id')->whereNull('system_key')->orderByDesc('type')->orderBy('code')->get();
        $people = book()->beneficiaries()->pluck('name', 'id')->all();
        $types = ['expense' => 'Pengeluaran', 'income' => 'Pemasukan'];

        return [
            'name' => ['label' => 'Nama kategori', 'rules' => ['required', 'string', 'max:80', Rule::unique('categories')->where('household_id', book()->id)->where('type', $type)->where('parent_id', $parentId ?: null)->ignore($item)]],
            // Jenis tidak bisa diubah setelah dibuat supaya laporan lama tetap benar.
            ...($item ? [] : ['type' => ['label' => 'Jenis', 'type' => 'select', 'options' => $types, 'default' => $type, 'rules' => ['required', Rule::in(array_keys($types))]],
                'parent_id' => ['label' => 'Kelompok', 'type' => 'select', 'options' => ['' => 'Jadikan kelompok baru'] + $parents->mapWithKeys(fn ($p) => [$p->id => $p->code.' '.$p->name])->all(), 'default' => $parentId, 'rules' => ['nullable', 'uuid', self::owned('categories')->where('type', $type)->whereNull('parent_id')->whereNull('system_key')]]]),
            ...($item?->parent_id ? ['parent_id' => ['label' => 'Kelompok', 'type' => 'select', 'options' => $parents->where('type', $type)->mapWithKeys(fn ($p) => [$p->id => $p->code.' '.$p->name])->all(), 'rules' => ['required', 'uuid', self::owned('categories')->where('type', $type)->whereNull('parent_id')->whereNull('system_key')]]] : []),
            'code' => ['label' => 'Kode akun', 'hint' => $item ? null : 'Kosongkan supaya kode dibuat otomatis mengikuti kelompoknya.', 'rules' => [$item ? 'required' : 'nullable', 'string', 'max:10']],
            ...($item?->system_key ? [] : ['analysis_class' => ['label' => 'Kelompok analisa', 'type' => 'select', 'options' => ['' => 'Ikuti bawaan'] + ($item ? Labels::CLASSES[$type] : array_merge(...array_values(Labels::CLASSES))), 'hint' => 'Dipakai Analisa Keuangan untuk membedakan kebutuhan pokok, gaya hidup, dan lainnya.', 'rules' => ['nullable', Rule::in(array_keys(Labels::CLASSES[$type] ?? []))]]]),
            'beneficiary_id' => ['label' => 'Otomatis untuk', 'type' => 'select', 'options' => ['' => 'Pilih saat mencatat'] + $people, 'rules' => ['nullable', 'uuid', self::owned('beneficiaries')]],
            'icon' => ['label' => 'Ikon', 'type' => 'icon', 'default' => 'tag', 'rules' => ['required', Rule::in(Labels::ICONS)]],
            'is_archived' => ['label' => 'Sembunyikan kategori', 'type' => 'checkbox', 'rules' => ['boolean']],
        ];
    }

    protected function persist(Model $item, array $data): Model
    {
        if (! $item->exists) {
            $data['code'] ??= Category::nextCode(book()->id, $data['type'], empty($data['parent_id']) ? null : Category::find($data['parent_id']));
        } elseif (($data['parent_id'] ?? $item->parent_id) != $item->parent_id && $data['code'] === $item->code) {
            $data['code'] = Category::nextCode(book()->id, $item->type, Category::find($data['parent_id']));
        }
        $data['code'] = trim($data['code']);
        if ($data['code'] !== $item->code && $why = (new Coa(book()))->codeError($data['code'], $data['type'] ?? $item->type)) {
            throw ValidationException::withMessages(['code' => $why]);
        }

        return parent::persist($item, $data);
    }

    protected function moveTo(Model $item): array
    {
        if ($item->system_key || $item->children()->exists() || ! $this->blocked($item)) {
            return [];
        }

        return book()->categories()->where('type', $item->type)->whereNull('system_key')->whereKeyNot($item->id)->orderBy('code')->get()->mapWithKeys(fn ($c) => [$c->id => "$c->code $c->name"])->all();
    }

    /** Kategori yang sudah dipakai bisa dihapus setelah semua catatannya dipindahkan. */
    public function destroy(string $id)
    {
        $item = $this->find($id);
        if (request()->filled('move_to') && $options = $this->moveTo($item)) {
            $to = request()->validate(['move_to' => [Rule::in(array_keys($options))]], [], ['move_to' => 'akun tujuan'])['move_to'];
            DB::transaction(function () use ($item, $to) {
                $item->transactions()->update(['category_id' => $to]);
                book()->recurring()->where('category_id', $item->id)->update(['category_id' => $to]);
                // Anggaran hanya ada di tingkat kelompok.
                $group = Category::find($to)->parent_id ?? $to;
                foreach (book()->budgets()->where('category_id', $item->id)->get() as $b) {
                    $target = Budget::firstOrNew(['household_id' => $b->household_id, 'category_id' => $group, 'period' => $b->period]);
                    $target->amount = (float) $target->amount + (float) $b->amount;
                    $target->save();
                    $b->delete();
                }
            });
        }

        return parent::destroy($id);
    }

    protected function blocked(Model $item): ?string
    {
        if ($item->system_key) {
            return 'Akun ini dipakai aplikasi untuk mencatat bunga dan biaya admin, jadi tidak bisa dihapus.';
        }
        if ($item->children()->exists()) {
            return 'Kelompok ini masih punya rincian. Hapus atau sembunyikan rinciannya dahulu.';
        }
        $used = $item->transactions()->exists() || book()->recurring()->where('category_id', $item->id)->exists();

        return $used ? 'Akun ini sudah dipakai di transaksi. Pindahkan transaksinya ke akun lain, atau centang Sembunyikan kategori di atas.' : null;
    }
}
