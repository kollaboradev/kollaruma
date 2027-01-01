<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;

class GoalEntry extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['date' => 'date', 'amount' => 'decimal:2'];

    public function bookParent(): ?array
    {
        return [Goal::class, 'goal_id'];
    }
}
