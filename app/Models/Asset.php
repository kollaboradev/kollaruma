<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use App\Models\Concerns\PostsToLedger;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\HasMany;

class Asset extends Model
{
    use BelongsToHousehold, PostsToLedger;

    protected $guarded = ['id'];

    protected $casts = ['acquired_at' => 'date', 'sold_at' => 'date', 'cost' => 'decimal:2', 'salvage_value' => 'decimal:2', 'current_value' => 'decimal:2', 'sold_price' => 'decimal:2'];

    public function depreciations(): HasMany
    {
        return $this->hasMany(AssetDepreciation::class)->orderBy('sequence');
    }

    public function valuations(): HasMany
    {
        return $this->hasMany(AssetValuation::class)->orderByDesc('date');
    }
}
