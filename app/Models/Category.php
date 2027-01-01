<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;
use Illuminate\Database\Eloquent\Relations\HasMany;

class Category extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['is_archived' => 'boolean'];

    public function parent(): BelongsTo
    {
        return $this->belongsTo(Category::class, 'parent_id');
    }

    public function children(): HasMany
    {
        return $this->hasMany(Category::class, 'parent_id')->orderBy('code');
    }

    /** Kode berikutnya yang kosong: kelompok naik per 100, rincian naik per 1. */
    public static function nextCode(string $householdId, string $type, ?Category $parent = null): string
    {
        $codes = self::query()->pluck('code')->flip();
        $prefix = $type === 'income' ? '4-' : '5-';
        $n = $parent ? (int) substr($parent->code, 2) + 1 : 1000;
        while ($codes->has($prefix.$n)) {
            $n += $parent ? 1 : 100;
        }

        return $prefix.$n;
    }

    public function transactions(): HasMany
    {
        return $this->hasMany(Transaction::class);
    }

    public function hasBook(): bool
    {
        return false;
    }
}
