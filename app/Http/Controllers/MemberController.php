<?php

namespace App\Http\Controllers;

use App\Models\Beneficiary;
use App\Models\FamilyMember;
use App\Support\Labels;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Validation\Rule;
use Illuminate\Validation\ValidationException;

class MemberController extends CrudController
{
    protected string $model = FamilyMember::class;

    protected string $route = 'members';

    protected string $noun = 'Anggota keluarga';

    public function index()
    {
        return redirect()->route('family');
    }

    protected function fields(?Model $item): array
    {
        return [
            'name' => ['label' => 'Nama lengkap', 'rules' => ['required', 'string', 'max:120']],
            'relation' => ['label' => 'Hubungan', 'type' => 'select', 'options' => Labels::RELATION, 'default' => 'child', 'rules' => ['required', Rule::in(array_keys(Labels::RELATION))]],
            'birth_date' => ['label' => 'Tanggal lahir', 'type' => 'date', 'rules' => ['nullable', 'date_format:Y-m-d', 'before_or_equal:today', 'after:1900-01-01']],
            'occupation' => ['label' => 'Pekerjaan atau sekolah', 'rules' => ['nullable', 'string', 'max:120']],
            'phone' => ['label' => 'Telepon', 'rules' => ['nullable', 'string', 'max:30']],
            'beneficiary_id' => ['label' => 'Peruntukan di transaksi', 'type' => 'select', 'options' => ['' => 'Tidak dihubungkan'] + book()->beneficiaries()->orderBy('id')->pluck('name', 'id')->all(), 'hint' => 'Menghubungkan anggota ini dengan pilihan "Untuk siapa" saat mencatat.', 'rules' => ['nullable', 'uuid', self::owned('beneficiaries')]],
            'rename' => ['label' => 'Pakai nama ini di transaksi dan laporan', 'type' => 'checkbox', 'show' => "f.beneficiary_id !== ''", 'rules' => ['boolean']],
            'note' => ['label' => 'Catatan', 'rules' => ['nullable', 'string', 'max:190']],
        ];
    }

    protected function persist(Model $item, array $data): Model
    {
        $rename = $data['rename'];
        unset($data['rename']);
        if ($rename && ! empty($data['beneficiary_id'])) {
            $name = mb_substr($data['name'], 0, 80);
            if (Beneficiary::where('name', $name)->whereKeyNot($data['beneficiary_id'])->exists()) {
                throw ValidationException::withMessages(['rename' => 'Nama ini sudah dipakai peruntukan lain.']);
            }
            Beneficiary::find($data['beneficiary_id'])->update(['name' => $name]);
        }

        return parent::persist($item, $data);
    }
}
