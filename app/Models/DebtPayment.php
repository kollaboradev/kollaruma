<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use App\Models\Concerns\PostsToLedger;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

class DebtPayment extends Model
{
    use BelongsToHousehold, PostsToLedger;

    protected $guarded = ['id'];

    protected $casts = ['date' => 'date', 'principal' => 'decimal:2', 'interest' => 'decimal:2'];

    public function debt(): BelongsTo
    {
        return $this->belongsTo(Debt::class);
    }

    public function account(): BelongsTo
    {
        return $this->belongsTo(Account::class);
    }

    public function bookParent(): ?array
    {
        return [Debt::class, 'debt_id'];
    }
}
