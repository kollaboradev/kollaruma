<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Concerns\HasUuids;
use Illuminate\Database\Eloquent\Model;

class MarketPrice extends Model
{
    use HasUuids;

    protected $guarded = ['id'];

    protected $casts = ['date' => 'date', 'weight' => 'float', 'price' => 'float', 'store_price' => 'float'];
}
