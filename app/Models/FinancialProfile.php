<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use App\Support\Tenant;
use Illuminate\Database\Eloquent\Collection;
use Illuminate\Database\Eloquent\Model;

/** Data untuk Analisa Keuangan. Kolom kosong berarti "belum diisi". */
class FinancialProfile extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['birth_date' => 'date', 'dependants' => 'integer', 'retire_age' => 'integer', 'life_cover' => 'float', 'no_debt' => 'boolean', 'no_invest' => 'boolean',
        'inflation' => 'float', 'return_before' => 'float', 'return_after' => 'float', 'years' => 'integer', 'spending_share' => 'float'];

    /**
     * Isian pengguna, dilengkapi dari data anggota keluarga bila kosong.
     *
     * @return array{values: array<string, mixed>, guessed: string[]} guessed: kolom yang diambil dari profil keluarga
     */
    public static function resolve(Household $home): array
    {
        $p = self::query()->first() ?? new self;
        $members = Tenant::isFamily() ? $home->members()->get() : new Collection;
        $relations = $members->countBy('relation');
        $values = $p->only(['birth_date', 'marital', 'dependants', 'income_type', 'retire_age', 'health', 'life_cover', 'inflation', 'return_before', 'return_after', 'years', 'spending_share']) + ['no_debt' => (bool) $p->no_debt, 'no_invest' => (bool) $p->no_invest];
        $guess = [
            'birth_date' => $members->firstWhere('relation', Tenant::member()?->relationship)?->birth_date,
            'marital' => $relations->has(['husband', 'wife']) ? 'married' : null,
            'dependants' => $relations->has('child') ? $relations['child'] : null,
        ];
        $guessed = [];
        foreach ($guess as $k => $v) {
            if ($values[$k] === null && $v !== null) {
                $values[$k] = $v;
                $guessed[] = $k;
            }
        }

        return ['values' => $values, 'guessed' => $guessed];
    }
}
