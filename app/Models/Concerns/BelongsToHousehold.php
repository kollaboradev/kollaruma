<?php

namespace App\Models\Concerns;

use App\Models\Household;
use App\Support\Tenant;
use Illuminate\Database\Eloquent\Builder;
use Illuminate\Database\Eloquent\Concerns\HasUuids;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

/**
 * Data milik satu keluarga. Pemisahan antar keluarga ditegakkan database; di sini kueri dibatasi lagi ke
 * pembukuan yang sedang dibuka (Keluarga, Pribadi, atau anak) supaya data pribadi tidak tercampur ke total keluarga.
 */
trait BelongsToHousehold
{
    use HasUuids;

    protected static function bootBelongsToHousehold(): void
    {
        static::addGlobalScope('book', function (Builder $q) {
            $model = $q->getModel();
            $q->where($model->qualifyColumn('household_id'), Tenant::householdId());
            if ($parent = $model->bookParent()) {
                $q->whereIn($model->qualifyColumn($parent[1]), $parent[0]::query()->select('id'));
            } elseif ($model->hasBook() && Tenant::scope() !== Tenant::ALL) {
                $q->where($model->qualifyColumn('private_to'), Tenant::privateTo());
            }
        });
        static::creating(function ($model) {
            $set = $model->getAttributes();
            $model->household_id ??= Tenant::householdId();
            if (! array_key_exists('created_by', $set)) {
                $model->created_by = Tenant::userId();
            }
            if ($model->hasBook() && ! array_key_exists('private_to', $set)) {
                $model->private_to = Tenant::privateTo();
            }
        });
    }

    /** Tabel rincian mengikuti induknya: [model induk, kolom]. */
    public function bookParent(): ?array
    {
        return null;
    }

    /** false untuk daftar yang dipakai semua pembukuan dalam satu keluarga, misalnya kategori. */
    public function hasBook(): bool
    {
        return $this->bookParent() === null;
    }

    public function household(): BelongsTo
    {
        return $this->belongsTo(Household::class);
    }
}
