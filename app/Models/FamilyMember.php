<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

class FamilyMember extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['birth_date' => 'date'];

    public function beneficiary(): BelongsTo
    {
        return $this->belongsTo(Beneficiary::class);
    }

    public function hasBook(): bool
    {
        return false;
    }
}
