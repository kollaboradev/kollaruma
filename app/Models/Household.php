<?php

namespace App\Models;

use App\Support\Tenant;
use Illuminate\Database\Eloquent\Concerns\HasUuids;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\HasMany;
use Illuminate\Database\Eloquent\Relations\HasOne;
use Illuminate\Support\Carbon;

/** Satu keluarga = satu pelanggan. Semua data keuangan dijangkau dari sini, pada pembukuan yang sedang dibuka. */
class Household extends Model
{
    use HasUuids;

    protected $guarded = ['id'];

    protected $casts = ['opening_date' => 'date', 'delete_at' => 'datetime'];

    /** Tanggal mulai pembukuan yang terbuka: milik keluarga, atau milik pembukuan pribadi. */
    public function openingDate(): ?Carbon
    {
        $owner = Tenant::privateTo();

        return $owner ? HouseholdMember::where('user_id', $owner)->first()?->opening_date : $this->opening_date;
    }

    public function setOpeningDate(string $date): void
    {
        $owner = Tenant::privateTo();
        $owner ? HouseholdMember::where('user_id', $owner)->update(['opening_date' => $date]) : $this->forceFill(['opening_date' => $date])->save();
    }

    /** Akun login di keluarga ini, termasuk yang sudah dikeluarkan supaya nama pencatatnya tetap terbaca. */
    public function memberships(): HasMany
    {
        return $this->hasMany(HouseholdMember::class)->orderBy('id');
    }

    public function roles(): HasMany
    {
        return $this->hasMany(Role::class)->orderByDesc('is_system')->orderBy('id');
    }

    public function invitations(): HasMany
    {
        return $this->hasMany(Invitation::class)->orderByDesc('id');
    }

    /** Data diri untuk laporan dan analisa, terpisah dari akun login. */
    public function members(): HasMany
    {
        return $this->hasMany(FamilyMember::class);
    }

    public function financialProfile(): HasOne
    {
        return $this->hasOne(FinancialProfile::class);
    }

    public function accounts(): HasMany
    {
        return $this->hasMany(Account::class);
    }

    public function categories(): HasMany
    {
        return $this->hasMany(Category::class);
    }

    public function beneficiaries(): HasMany
    {
        return $this->hasMany(Beneficiary::class);
    }

    public function transactions(): HasMany
    {
        return $this->hasMany(Transaction::class);
    }

    public function budgets(): HasMany
    {
        return $this->hasMany(Budget::class);
    }

    public function assets(): HasMany
    {
        return $this->hasMany(Asset::class);
    }

    public function debts(): HasMany
    {
        return $this->hasMany(Debt::class);
    }

    public function investments(): HasMany
    {
        return $this->hasMany(Investment::class);
    }

    public function goals(): HasMany
    {
        return $this->hasMany(Goal::class);
    }

    public function recurring(): HasMany
    {
        return $this->hasMany(RecurringTransaction::class);
    }

    public function ledgerAccounts(): HasMany
    {
        return $this->hasMany(LedgerAccount::class);
    }

    public function snapshots(): HasMany
    {
        return $this->hasMany(NetWorthSnapshot::class);
    }
}
