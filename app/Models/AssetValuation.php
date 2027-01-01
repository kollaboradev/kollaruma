<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;

class AssetValuation extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['date' => 'date', 'value' => 'decimal:2'];

    public function bookParent(): ?array
    {
        return [Asset::class, 'asset_id'];
    }
}
