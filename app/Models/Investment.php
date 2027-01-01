<?php

namespace App\Models;

use App\Models\Concerns\BelongsToHousehold;
use App\Support\Labels;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\HasMany;
use Illuminate\Support\Carbon;

class Investment extends Model
{
    use BelongsToHousehold;

    protected $guarded = ['id'];

    protected $casts = ['quantity' => 'float', 'avg_cost' => 'float', 'current_price' => 'float', 'priced_at' => 'date', 'annual_rate' => 'float', 'tax_rate' => 'float', 'maturity_date' => 'date', 'unit_weight' => 'float', 'store_price' => 'float', 'auto_price' => 'boolean'];

    protected static function booted(): void
    {
        // Hapus satu per satu supaya transaksi tiap anak ikut terhapus.
        static::deleting(fn ($m) => $m->trades()->get()->each->delete());
    }

    public function trades(): HasMany
    {
        return $this->hasMany(InvestmentTrade::class)->orderByDesc('date')->orderByDesc('id');
    }

    public function prices(): HasMany
    {
        return $this->hasMany(InvestmentPrice::class)->orderBy('date');
    }

    /** Tetapkan harga pasar per tanggal. Harga terkini mengikuti tanggal paling baru. */
    public function setPrice($date, float $price): void
    {
        $date = Carbon::parse($date)->toDateString();
        $row = $this->prices()->whereDate('date', $date)->first() ?? $this->prices()->make(['date' => $date]);
        $row->fill(['price' => $price])->save();
        if (! $this->priced_at || $this->priced_at->lte($date)) {
            $this->update(['current_price' => $price, 'priced_at' => $date]);
        }
    }

    /** Emas batangan dihitung per keping. */
    public function isBar(): bool
    {
        return $this->type === 'gold' && $this->unit_weight > 0;
    }

    /** Deposito, P2P, dan usaha dicatat dari nominalnya, bukan jumlah unit. */
    public function isNominal(): bool
    {
        return ! isset(Labels::UNIT[$this->type]);
    }

    /** Punya sumber harga otomatis. */
    public function isQuoted(): bool
    {
        return $this->type === 'gold' ? isset(Labels::GOLD[$this->brand][1]) : in_array($this->type, ['stock', 'crypto']) && $this->code;
    }

    public function amountText(?float $quantity = null): string
    {
        $q = $quantity ?? $this->quantity;
        if ($this->isNominal()) {
            return Labels::INVESTMENT[$this->type];
        }
        if ($this->isBar()) {
            return qty($q / $this->unit_weight, 4).' keping x '.qty($this->unit_weight, 4).' gram'.(abs($q - $this->unit_weight) > 1e-6 ? ' = '.qty($q, 4).' gram' : '');
        }

        return qty($q).' '.Labels::UNIT[$this->type].($this->type === 'stock' && $q >= 100 ? ' ('.qty($q / 100, 2).' lot)' : '');
    }

    /** Merek, kode, atau jenis yang membedakan barangnya. */
    public function detail(): string
    {
        return match ($this->type) {
            'gold' => Labels::GOLD[$this->brand][0] ?? 'Emas',
            'mutual_fund' => $this->kind ? 'Reksa dana '.mb_strtolower(Labels::FUND[$this->kind]) : Labels::INVESTMENT['mutual_fund'],
            default => $this->code ?: Labels::INVESTMENT[$this->type],
        };
    }

    /**
     * Rincian tiap pembelian yang masih dimiliki. Penjualan mengurangi pembelian paling lama lebih dulu.
     *
     * @return array<int, object{trade:InvestmentTrade, quantity:float, sold:float, cost:float, value:float, gain:float}>
     */
    public function lots(?string $to = null, ?float $price = null): array
    {
        $price ??= $this->current_price;
        $trades = $this->trades->filter(fn ($t) => ! $to || $t->date->toDateString() <= $to)->sortBy([['date', 'asc'], ['id', 'asc']]);
        $sold = (float) $trades->where('side', 'sell')->sum('quantity');
        $lots = [];
        foreach ($trades->where('side', 'buy') as $t) {
            $used = min($t->quantity, $sold);
            $sold = max(0, $sold - $used);
            $left = round($t->quantity - $used, 8);
            $cost = round(($t->quantity * $t->price + $t->fee) * ($t->quantity > 0 ? $left / $t->quantity : 0), 2);
            $value = round($left * $price, 2);
            $lots[] = (object) ['trade' => $t, 'quantity' => $left, 'sold' => $used, 'cost' => $cost, 'value' => $value, 'gain' => round($value - $cost, 2)];
        }

        return $lots;
    }

    /** Perkiraan bunga bersih yang sudah berjalan sejak penempatan atau pembayaran bunga terakhir. */
    public function accrued(): ?float
    {
        if (! $this->annual_rate || $this->quantity <= 0) {
            return null;
        }
        $from = $this->trades->first(fn ($t) => $t->side !== 'sell')?->date;
        $end = $this->maturity_date && $this->maturity_date->isPast() && ($this->rollover ?? 'none') === 'none' ? $this->maturity_date : today();

        return $from ? round($this->costBasis() * $this->annual_rate / 100 * max(0, $from->diffInDays($end)) / 365 * (1 - ($this->tax_rate ?? 0) / 100), 2) : null;
    }

    public function value(): float
    {
        return round($this->quantity * $this->current_price, 2);
    }

    public function costBasis(): float
    {
        return round($this->quantity * $this->avg_cost, 2);
    }
}
