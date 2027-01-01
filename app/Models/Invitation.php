<?php

namespace App\Models;

use App\Support\Tenant;
use Illuminate\Database\Eloquent\Concerns\HasUuids;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;
use Illuminate\Support\Facades\DB;

/** Undangan sekali pakai. Yang disimpan hanya hash tokennya. */
class Invitation extends Model
{
    use HasUuids;

    public const DAYS = 7;

    protected $guarded = ['id'];

    protected $hidden = ['token_hash'];

    protected $casts = ['expires_at' => 'datetime', 'accepted_at' => 'datetime', 'revoked_at' => 'datetime', 'consent_at' => 'datetime'];

    public static function hash(string $token): string
    {
        return hash('sha256', $token);
    }

    /** Buat undangan. Undangan lama untuk email yang sama tidak berlaku lagi; akun anak dicatat dengan persetujuan orang tua yang mengundang. */
    public static function make(string $email, Role $role, string $relationship, #[\SensitiveParameter] string $token): void
    {
        $email = mb_strtolower(trim($email));
        DB::transaction(function () use ($email, $role, $relationship, $token) {
            self::where('household_id', $role->household_id)->where('email', $email)->whereNull('accepted_at')->whereNull('revoked_at')->update(['revoked_at' => now()]);
            (new self)->forceFill([
                'household_id' => $role->household_id, 'email' => $email, 'role_id' => $role->id, 'relationship' => $relationship, 'token_hash' => self::hash($token),
                'expires_at' => now()->addDays(self::DAYS), 'invited_by' => Tenant::userId(), 'consent_at' => $role->key === 'child' ? now() : null,
            ])->save();
        });
    }

    public function role(): BelongsTo
    {
        return $this->belongsTo(Role::class);
    }

    public function isOpen(): bool
    {
        return ! $this->accepted_at && ! $this->revoked_at && $this->expires_at->isFuture();
    }
}
