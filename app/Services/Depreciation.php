<?php

namespace App\Services;

use App\Models\Asset;
use App\Models\Household;
use Carbon\CarbonInterface;
use Illuminate\Support\Facades\DB;

class Depreciation
{
    /**
     * Jadwal lengkap per bulan. Penyusutan ke-n jatuh n bulan setelah tanggal perolehan.
     * Dihitung dalam sen supaya jumlah seluruh penyusutan tepat = harga beli - nilai sisa.
     *
     * @return array<int, array{sequence:int, date:CarbonInterface, amount:float, book_value:float}>
     */
    public function schedule(Asset $asset): array
    {
        $life = (int) $asset->useful_life_months;
        if ($asset->method === 'none' || $life < 1) {
            return [];
        }
        $cost = (int) round($asset->cost * 100);
        $salvage = (int) round($asset->salvage_value * 100);
        $base = $cost - $salvage;
        $book = $cost;
        $rows = [];
        for ($n = 1; $n <= $life; $n++) {
            if ($asset->method === 'straight_line') {
                $amount = intdiv(2 * $base * $n + $life, 2 * $life) - intdiv(2 * $base * ($n - 1) + $life, 2 * $life);
            } else {
                // Saldo menurun ganda, beralih ke garis lurus saat hasilnya lebih besar.
                $amount = (int) round(max($book * 2 / $life, ($book - $salvage) / ($life - $n + 1)));
            }
            $amount = $n === $life ? $book - $salvage : min($amount, $book - $salvage);
            $book -= $amount;
            $rows[] = [
                'sequence' => $n,
                'date' => $asset->acquired_at->copy()->addMonthsNoOverflow($n),
                'amount' => $amount / 100,
                'book_value' => $book / 100,
            ];
        }

        return $rows;
    }

    /** Catat penyusutan yang sudah jatuh tempo. Aman dijalankan berulang kali. */
    public function sync(Asset $asset, bool $rebuild = false): void
    {
        DB::transaction(function () use ($asset, $rebuild) {
            $asset = Asset::lockForUpdate()->find($asset->id);
            // Tidak berizin mengubah aset: nilainya diperbarui proses harian.
            if (! $asset) {
                return;
            }
            if ($rebuild) {
                $asset->depreciations()->delete();
            }
            $limit = $asset->sold_at ?? today();
            $last = (int) $asset->depreciations()->max('sequence');
            $due = array_filter($this->schedule($asset), fn ($r) => $r['date']->lte($limit));
            $new = array_filter($due, fn ($r) => $r['sequence'] > $last);
            $asset->depreciations()->createMany($new);

            if ($asset->method === 'none') {
                $value = $asset->valuations()->value('value') ?? $asset->cost;
            } else {
                $value = $due ? end($due)['book_value'] : $asset->cost;
            }
            $asset->update(['current_value' => $value]);
        });
        $asset->refresh();
    }

    public function syncAll(Household $home): int
    {
        $assets = Asset::whereNull('sold_at')->where('method', '!=', 'none')
            ->where('household_id', $home->id)->get();
        $assets->each(fn ($a) => $this->sync($a));

        return $assets->count();
    }
}
