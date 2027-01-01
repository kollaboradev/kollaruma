<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;

class NetWorthSnapshot extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['period' => 'date', 'net_worth' => 'float'];
}
