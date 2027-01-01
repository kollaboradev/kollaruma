<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

class RecurringTransaction extends Model
{
    use BelongsToHousehold;

    /** Sudah jatuh tempo tetapi belum tercatat karena saldo rekeningnya kurang. */
    public function isHeld(): bool
    {
        return $this->is_active && $this->next_date->lte(today());
    }

    protected $guarded = ['id'];

    protected $casts = ['amount' => 'decimal:2', 'start_date' => 'date', 'next_date' => 'date', 'end_date' => 'date', 'is_active' => 'boolean'];

    public function account(): BelongsTo
    {
        return $this->belongsTo(Account::class);
    }

    public function toAccount(): BelongsTo
    {
        return $this->belongsTo(Account::class, 'to_account_id');
    }

    public function category(): BelongsTo
    {
        return $this->belongsTo(Category::class);
    }

    public function beneficiary(): BelongsTo
    {
        return $this->belongsTo(Beneficiary::class);
    }
}
