<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\HasMany;

class Beneficiary extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['is_archived' => 'boolean'];

    public function transactions(): HasMany
    {
        return $this->hasMany(Transaction::class);
    }

    public function hasBook(): bool
    {
        return false;
    }
}
