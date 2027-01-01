<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;

class InvestmentPrice extends Model
{
    use BelongsToHousehold;

    public $timestamps = false;

    protected $guarded = ['id'];

    protected $casts = ['date' => 'date', 'price' => 'float'];

    public function bookParent(): ?array
    {
        return [Investment::class, 'investment_id'];
    }
}
