<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use App\Models\Concerns\PostsToLedger;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\HasMany;

class Debt extends Model
{
    use BelongsToHousehold, PostsToLedger;

    protected $guarded = ['id'];

    protected $casts = ['start_date' => 'date', 'initial_balance' => 'decimal:2', 'balance' => 'decimal:2', 'apr' => 'float', 'minimum_payment' => 'decimal:2'];

    protected static function booted(): void
    {
        // Hapus satu per satu supaya transaksi tiap anak ikut terhapus.
        static::deleting(fn ($m) => $m->payments()->get()->each->delete());
    }

    public function payments(): HasMany
    {
        return $this->hasMany(DebtPayment::class)->orderByDesc('date')->orderByDesc('id');
    }
}
