<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use App\Models\Concerns\PostsToLedger;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

class InvestmentTrade extends Model
{
    use BelongsToHousehold, PostsToLedger;

    protected $guarded = ['id'];

    protected $casts = ['date' => 'date', 'quantity' => 'float', 'price' => 'float', 'fee' => 'decimal:2', 'realized_gain' => 'decimal:2'];

    public function investment(): BelongsTo
    {
        return $this->belongsTo(Investment::class);
    }

    public function account(): BelongsTo
    {
        return $this->belongsTo(Account::class);
    }

    public function bookParent(): ?array
    {
        return [Investment::class, 'investment_id'];
    }
}
