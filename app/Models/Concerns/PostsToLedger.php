<?php

namespace App\Models\Concerns;

use App\Models\Transaction;
use Illuminate\Database\Eloquent\Relations\MorphMany;

/** Model yang mencatat transaksi turunannya sendiri. Transaksi itu ikut terhapus bersama modelnya. */
trait PostsToLedger
{
    protected static function bootPostsToLedger(): void
    {
        static::deleting(fn ($model) => $model->ledger()->delete());
    }

    public function ledger(): MorphMany
    {
        return $this->morphMany(Transaction::class, 'source');
    }
}
