<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Concerns\HasUuids;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

/** Penghubung pengguna, keluarga, dan peran. Hubungan keluarga (suami, istri, anak) terpisah dari peran akses. */
class HouseholdMember extends Model
{
    use HasUuids;

    protected $guarded = ['id', 'household_id', 'user_id'];

    protected $casts = ['is_child' => 'boolean', 'opening_date' => 'date'];

    public function household(): BelongsTo
    {
        return $this->belongsTo(Household::class);
    }

    public function role(): BelongsTo
    {
        return $this->belongsTo(Role::class);
    }

    public function profile(): BelongsTo
    {
        return $this->belongsTo(Profile::class, 'user_id');
    }
}
