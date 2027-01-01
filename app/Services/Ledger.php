<?php

namespace App\Services;

use App\Models\Account;
use App\Models\Category;
use App\Models\Transaction;
use App\Models\Household;
use Illuminate\Support\Collection;
use App\Support\Tenant;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;

class Ledger
{
    /** Rekening milik pengguna beserta atribut `balance`. */
    public function accounts(Household $home, bool $withArchived = false): Collection
    {
        $own = Transaction::where('household_id', $home->id)
            ->groupBy('account_id')
            ->selectRaw("account_id, SUM(CASE WHEN type IN ('income','capital_in') THEN amount ELSE -amount END) AS total")
            ->pluck('total', 'account_id');
        $incoming = Transaction::where('household_id', $home->id)->where('type', 'transfer')
            ->groupBy('to_account_id')
            ->selectRaw('to_account_id, SUM(amount) AS total')
            ->pluck('total', 'to_account_id');

        return Account::where('household_id', $home->id)
            ->when(! $withArchived, fn ($q) => $q->where('is_archived', false))
            ->orderBy('type')->orderBy('name')->get()
            ->each(fn ($a) => $a->setAttribute('balance', round(
                (float) $a->opening_balance + (float) ($own[$a->id] ?? 0) + (float) ($incoming[$a->id] ?? 0), 2
            )));
    }

    /** Simpan transaksi harian; biaya admin transfer menjadi pengeluaran turunan. */
    public function save(Household $home, array $data, ?Transaction $tx = null): Transaction
    {
        return DB::transaction(function () use ($home, $data, $tx) {
            $fee = (float) ($data['fee'] ?? 0);
            unset($data['fee']);
            $isTransfer = $data['type'] === 'transfer';
            if ($isTransfer && ! $tx && $pair = $this->crossing($data)) {
                return $this->movePrivate($data, $fee, ...$pair);
            }
            $data['to_account_id'] = $isTransfer ? $data['to_account_id'] : null;
            $data['category_id'] = $isTransfer ? null : $data['category_id'];
            $data['beneficiary_id'] = $isTransfer ? null : ($data['beneficiary_id'] ?? Category::whereKey($data['category_id'])->value('beneficiary_id'));

            $tx ??= new Transaction;
            $tx->fill($data)->save();
            $tx->ledger()->delete();
            if ($isTransfer && $fee > 0) {
                $this->post($tx, $home->id, 'expense', $tx->account_id, $fee, $tx->date, 'Biaya admin transfer', 'admin_fee');
            }

            return $tx;
        });
    }

    /**
     * Pemindahan antara rekening bersama dan rekening pribadi dicatat sebagai dua sisi yang terpisah,
     * sehingga anggota lain hanya melihat "Dana ke rekening pribadi" tanpa nama rekening tujuannya.
     *
     * @return array{0:Account, 1:Account}|null rekening asal dan tujuan bila pembukuannya berbeda
     */
    private function crossing(array $data): ?array
    {
        $both = Tenant::in(Tenant::ALL, fn () => Account::whereKey([$data['account_id'], $data['to_account_id']])->get()->keyBy('id'));
        [$from, $to] = [$both[$data['account_id']], $both[$data['to_account_id']]];

        return $from->private_to === $to->private_to ? null : [$from, $to];
    }

    private function movePrivate(array $data, float $fee, Account $from, Account $to): Transaction
    {
        $pair = (string) Str::uuid7();
        $side = fn (Account $own, Account $other, string $type) => Transaction::create([
            'type' => $type, 'account_id' => $own->id, 'private_to' => $own->private_to, 'amount' => $data['amount'], 'date' => $data['date'],
            'description' => $own->private_to === null
                ? ($type === 'capital_out' ? 'Dana ke rekening pribadi' : 'Dana dari rekening pribadi')
                : (($data['description'] ?? '') ?: ($type === 'capital_out' ? "Dana ke {$other->name}" : "Dana dari {$other->name}")),
            'source_type' => 'private_transfer', 'source_id' => $pair,
        ]);
        $side($to, $from, 'capital_in');
        $out = $side($from, $to, 'capital_out');
        if ($fee > 0) {
            Tenant::in($from->private_to ?? Tenant::FAMILY, fn () => $this->post($out, $out->household_id, 'expense', $from->id, $fee, $out->date, 'Biaya admin transfer', 'admin_fee'));
        }

        return $out;
    }

    /** Hapus kedua sisi pemindahan sekaligus. Database hanya mengizinkan pencatatnya. */
    public function removePrivateTransfer(Transaction $tx): void
    {
        Tenant::in(Tenant::ALL, function () use ($tx) {
            $sides = Transaction::where('source_type', 'private_transfer')->where('source_id', $tx->source_id)->get();
            abort_if($sides->count() !== 2, 403, 'Pemindahan ini hanya bisa dihapus oleh yang mencatatnya.');
            $sides->each->delete();
        });
    }

    /** Catat transaksi turunan dari aset, utang, investasi, atau transfer. */
    public function post($source, string $householdId, string $type, string $accountId, float $amount, $date, string $description, ?string $systemCategory = null): void
    {
        if ($amount <= 0) {
            return;
        }
        $source->ledger()->create([
            'household_id' => $householdId,
            'type' => $type,
            'account_id' => $accountId,
            'amount' => round($amount, 2),
            'date' => $date,
            'description' => mb_substr($description, 0, 190),
            'category_id' => $systemCategory ? $this->systemCategory($householdId, $systemCategory)->id : null,
        ]);
    }

    public function systemCategory(string $householdId, string $key): Category
    {
        [$type, $code, $name, $icon] = Defaults::SYSTEM_CATEGORIES[$key];
        $found = Category::where('household_id', $householdId)->where('system_key', $key)->first();
        if ($found) {
            return $found;
        }

        // Kode bawaannya bisa sudah dipakai kelompok buatan pengguna.
        if (Category::where('household_id', $householdId)->where('code', $code)->exists()) {
            $code = Category::nextCode($householdId, $type);
        }

        return Category::create(['household_id' => $householdId, 'type' => $type, 'code' => $code, 'name' => $name, 'icon' => $icon, 'system_key' => $key]);
    }
}
