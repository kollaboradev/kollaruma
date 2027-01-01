<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use Illuminate\Database\Eloquent\Model;

class PlanCheck extends Model
{
    use BelongsToHousehold;

    public $timestamps = false;

    protected $guarded = ['id'];

    protected $casts = ['done_at' => 'datetime'];
}
