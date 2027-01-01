<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Concerns\HasUuids;
use Illuminate\Database\Eloquent\Model;

/** Nama dan foto. ID-nya sama dengan ID akun login. */
class Profile extends Model
{
    use HasUuids;

    protected $guarded = [];

    /** Nama yang dilihat anggota keluarga lain. */
    public function getNameAttribute(): string
    {
        return $this->full_name ?: ($this->nickname ?: 'Tanpa nama');
    }
}
