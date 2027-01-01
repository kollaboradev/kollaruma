<?php

namespace App\Services;

use App\Models\RecurringTransaction;
use App\Models\Household;
use App\Support\Tenant;
use Carbon\CarbonInterface;
use Illuminate\Support\Facades\DB;

class Recurring
{
    public function __construct(private Ledger $ledger) {}

    /** Kejadian ke-n selalu dihitung dari tanggal mulai, sehingga tanggal 31 tidak bergeser setelah Februari. */
    public static function occurrence(RecurringTransaction $r, int $n): CarbonInterface
    {
        $start = $r->start_date->copy();

        return match ($r->frequency) {
            'weekly' => $start->addWeeks($n),
            'monthly' => $start->addMonthsNoOverflow($n),
            'yearly' => $start->addYearsNoOverflow($n),
        };
    }

    public function run(Household $home): int
    {
        $count = 0;
        $ids = RecurringTransaction::where('is_active', true)->whereDate('next_date', '<=', today())
            ->where('household_id', $home->id)->orderBy('next_date')->orderBy('type')->pluck('id');
        foreach ($ids as $id) {
            $count += DB::transaction(function () use ($id, $home) {
                // Jadwal yang tidak boleh diubah pengguna ini tidak ikut terkunci, jadi dilewati dan menunggu proses harian.
                $r = RecurringTransaction::lockForUpdate()->find($id);
                $n = 0;
                while ($r && $r->is_active && $r->next_date->lte(today())) {
                    if ($r->end_date && $r->next_date->gt($r->end_date)) {
                        $r->is_active = false;
                        break;
                    }
                    if (! $this->affordable($home, $r)) {
                        break;
                    }
                    $this->ledger->save($home, [
                        ...$r->only(['type', 'account_id', 'to_account_id', 'category_id', 'beneficiary_id', 'amount', 'description']),
                        'date' => $r->next_date, 'source_type' => 'recurring', 'source_id' => $r->id,
                        // Jadwal buatan orang lain dicatat tanpa nama, karena bukan pengguna ini yang membuatnya.
                        'created_by' => in_array(Tenant::userId(), [null, $r->created_by], true) ? $r->created_by : null,
                    ]);
                    $r->runs++;
                    $r->next_date = self::occurrence($r, $r->runs);
                    $n++;
                }
                $r?->save();

                return $n;
            });
        }

        return $count;
    }

    /** Tagihan ditahan sampai saldonya cukup, lalu dicatat sendiri pada tanggal aslinya. */
    private function affordable(Household $home, RecurringTransaction $r): bool
    {
        if ($r->type === 'income') {
            return true;
        }
        $account = $this->ledger->accounts($home, true)->firstWhere('id', $r->account_id);

        return $account->type === 'credit' || $account->balance >= (float) $r->amount;
    }

    /** Lewati jadwal yang terlewat selama dijeda. */
    public function resume(RecurringTransaction $r): void
    {
        while ($r->next_date->lt(today())) {
            $r->runs++;
            $r->next_date = self::occurrence($r, $r->runs);
        }
        $r->is_active = true;
        $r->save();
    }
}
