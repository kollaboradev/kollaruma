<?php

namespace App\Services;

use App\Models\Category;
use App\Models\Investment;
use App\Models\InvestmentTrade;
use App\Support\Labels;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;

class Investments
{
    public function __construct(private Ledger $ledger, private PriceFeed $feed) {}

    public function trade(Investment $investment, array $data): InvestmentTrade
    {
        return DB::transaction(function () use ($investment, $data) {
            $investment = Investment::lockForUpdate()->findOrFail($investment->id);
            $trade = $investment->trades()->create(['fee' => 0, ...$data]);
            $this->rebuild($investment);
            if ($trade->account_id) {
                $gross = $trade->quantity * $trade->price;
                $buy = $trade->side === 'buy';
                $this->ledger->post($trade, $investment->household_id, $buy ? 'capital_out' : 'capital_in', $trade->account_id,
                    $buy ? $gross + $trade->fee : $gross - $trade->fee, $trade->date, ($buy ? 'Beli ' : 'Jual ').$investment->name);
            }
            // Harga transaksi menjadi harga pasar pada tanggal itu. Emas dikecualikan bila sudah punya harga:
            // harga belinya adalah harga toko, sedangkan nilainya memakai harga jual kembali.
            // Pencairan deposito dan P2P juga tidak mengubah nilai sisanya.
            $keep = $investment->type === 'gold' ? $investment->prices()->whereDate('date', '<=', $trade->date)->exists() : $trade->side === 'sell' && in_array($investment->type, ['deposit', 'p2p']);
            if (! $keep) {
                $investment->setPrice($trade->date, $trade->price);
            }
            $this->feed->apply($investment);

            return $trade;
        });
    }

    /** Dividen, kupon, bunga, atau bagi hasil: masuk rekening dan laba rugi sebagai pemasukan. */
    public function income(Investment $investment, array $data): InvestmentTrade
    {
        return DB::transaction(function () use ($investment, $data) {
            [$label, $code] = Labels::YIELD[$investment->type];
            $amount = round((float) $data['amount'], 2);
            $trade = $investment->trades()->create(['side' => 'income', 'date' => $data['date'], 'account_id' => $data['account_id'], 'quantity' => 0, 'price' => 0, 'realized_gain' => $amount]);
            $category = Category::where('household_id', $investment->household_id)->where('type', 'income')->whereIn('code', [$code, substr($code, 0, 4).'00'])->orderByDesc('code')->first()
                ?? $this->ledger->systemCategory($investment->household_id, 'interest_income');
            $this->ledger->post($trade, $investment->household_id, 'income', $data['account_id'], $amount, $data['date'], "$label {$investment->name}");
            $trade->ledger()->update(['category_id' => $category->id]);

            return $trade;
        });
    }

    public function removeTrade(InvestmentTrade $trade): void
    {
        DB::transaction(function () use ($trade) {
            $investment = Investment::lockForUpdate()->findOrFail($trade->investment_id);
            $trade->delete();
            $this->rebuild($investment);
        });
    }

    /** Susun ulang jumlah unit, harga rata-rata, dan laba terealisasi dari riwayat transaksi. */
    private function rebuild(Investment $investment): void
    {
        $qty = $avg = 0.0;
        foreach ($investment->trades()->where('side', '!=', 'income')->reorder('date')->orderBy('id')->get() as $t) {
            if ($t->side === 'buy') {
                $avg = ($qty * $avg + $t->quantity * $t->price + $t->fee) / ($qty + $t->quantity);
                $qty += $t->quantity;

                continue;
            }
            if ($t->quantity > $qty + 1e-6) {
                throw ValidationException::withMessages(['quantity' => 'Jumlah yang dijual melebihi yang dimiliki pada tanggal tersebut.']);
            }
            $t->update(['realized_gain' => round($t->quantity * ($t->price - $avg) - $t->fee, 2)]);
            $qty = max(0, $qty - $t->quantity);
            if ($qty < 1e-6) {
                $qty = 0.0;
            }
        }
        $investment->update(['quantity' => round($qty, 8), 'avg_cost' => round($avg, 6)]);
    }
}
