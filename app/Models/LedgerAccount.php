<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use App\Models\Concerns\PostsToLedger;
use Illuminate\Database\Eloquent\Model;

/** Akun aset, liabilitas, atau ekuitas buatan sendiri. Baris is_system mengganti nama atau menyembunyikan akun bawaan. */
class LedgerAccount extends Model
{
    use BelongsToHousehold, PostsToLedger;

    protected $guarded = ['id'];

    protected $casts = ['opening_balance' => 'decimal:2', 'is_system' => 'boolean', 'is_hidden' => 'boolean'];

    /** Saldo menurut saldo normal akun. Uang keluar dari rekening menambah aset dan mengurangi liabilitas atau ekuitas. */
    public function balance(): float
    {
        $moved = (float) $this->ledger()->selectRaw("SUM(CASE WHEN type = 'capital_out' THEN amount ELSE -amount END) AS total")->value('total');

        return round((float) $this->opening_balance + ($this->type === 'asset' ? $moved : -$moved), 2);
    }
}
