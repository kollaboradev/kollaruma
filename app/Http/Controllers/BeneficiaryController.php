<?php

namespace App\Http\Controllers;

use App\Models\Beneficiary;
use App\Support\Labels;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Validation\Rule;

class BeneficiaryController extends CrudController
{
    protected string $model = Beneficiary::class;

    protected string $route = 'beneficiaries';

    protected string $noun = 'Peruntukan';

    public function index()
    {
        return redirect()->route('categories.index');
    }

    protected function fields(?Model $item): array
    {
        return [
            'name' => ['label' => 'Nama peruntukan', 'hint' => 'Misalnya: Rumah tangga, Pribadi, atau nama anak', 'rules' => ['required', 'string', 'max:80', Rule::unique('beneficiaries')->where('household_id', book()->id)->ignore($item)]],
            'icon' => ['label' => 'Ikon', 'type' => 'icon', 'default' => 'user', 'rules' => ['required', Rule::in(Labels::ICONS)]],
            'is_archived' => ['label' => 'Sembunyikan peruntukan', 'type' => 'checkbox', 'rules' => ['boolean']],
        ];
    }

    protected function blocked(Model $item): ?string
    {
        return $item->transactions()->exists() ? 'Peruntukan ini sudah dipakai di transaksi. Sembunyikan saja supaya laporannya tetap utuh.' : null;
    }
}
