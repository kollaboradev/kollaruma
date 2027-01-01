<?php

namespace App\Http\Middleware;

use App\Services\Ledger;
use App\Support\Tenant;
use Closure;
use Illuminate\Http\Request;
use Illuminate\Support\Collection;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;
use Throwable;

/**
 * Saldo kas, bank, e-wallet, dan tabungan tidak boleh menjadi minus. Berlaku untuk semua perubahan data:
 * pengeluaran, transfer, cicilan, beli aset, investasi, juga saat mengubah atau menghapus catatan.
 * Kartu kredit dan paylater dikecualikan karena saldonya memang utang.
 */
class GuardBalance
{
    public function __construct(private Ledger $ledger) {}

    /** Pemindahan antar pembukuan menyentuh dua sisi, jadi semua rekening yang boleh dilihat ikut diperiksa. */
    private function balances(): Collection
    {
        return Tenant::in(Tenant::ALL, fn () => $this->ledger->accounts(book(), true));
    }

    public function handle(Request $request, Closure $next)
    {
        if ($request->isMethodSafe()) {
            return $next($request);
        }
        DB::beginTransaction();
        try {
            // Suami dan istri bisa menyimpan bersamaan: yang kedua menunggu, lalu memakai saldo terbaru.
            DB::select('SELECT pg_advisory_xact_lock(hashtextextended(?, 0))', [Tenant::householdId()]);
            $before = $this->balances()->pluck('balance', 'id');
            $response = $next($request);
            if (! empty($response->exception)) {
                DB::rollBack();

                return $response;
            }
            foreach ($this->balances() as $a) {
                $old = $before[$a->id] ?? 0;
                if ($a->type !== 'credit' && $a->balance < 0 && $a->balance < $old) {
                    $request->session()->forget('status');
                    throw ValidationException::withMessages(['account_id' => "Saldo {$a->name} tidak cukup. Sisa saldo ".money($old).', kurang '.money(-$a->balance).'.']);
                }
            }
            DB::commit();

            return $response;
        } catch (Throwable $e) {
            DB::rollBack();
            throw $e;
        }
    }
}
