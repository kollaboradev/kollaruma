<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;

class AssetDepreciation extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['date' => 'date', 'amount' => 'decimal:2', 'book_value' => 'decimal:2'];

    public $timestamps = false;

    public function bookParent(): ?array
    {
        return [Asset::class, 'asset_id'];
    }
}
