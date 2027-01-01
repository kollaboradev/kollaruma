<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use App\Models\Concerns\PostsToLedger;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;
use Illuminate\Database\Eloquent\Relations\MorphTo;

class Transaction extends Model
{
    use BelongsToHousehold, PostsToLedger;

    protected $guarded = ['id'];

    protected $casts = ['date' => 'date', 'amount' => 'decimal:2'];

    public function creator(): BelongsTo
    {
        return $this->belongsTo(Profile::class, 'created_by');
    }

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

    public function source(): MorphTo
    {
        return $this->morphTo();
    }

    /** Salah satu sisi pemindahan antara rekening bersama dan pribadi. */
    public function isPrivateTransfer(): bool
    {
        return $this->source_type === 'private_transfer';
    }

    /** Transaksi turunan (cicilan, beli aset, biaya admin) hanya diubah lewat sumbernya. */
    public function isDerived(): bool
    {
        return $this->source_type !== null && $this->source_type !== 'recurring';
    }
}
