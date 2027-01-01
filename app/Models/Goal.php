<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\HasMany;

class Goal extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['target_amount' => 'decimal:2', 'target_date' => 'date'];

    public function entries(): HasMany
    {
        return $this->hasMany(GoalEntry::class)->orderByDesc('date')->orderByDesc('id');
    }
}
