<?php

namespace App\Services\Accounting;

use App\Models\Asset;
use App\Models\Debt;
use App\Models\Investment;
use App\Models\LedgerAccount;
use App\Models\Transaction;
use App\Models\Household;
use App\Support\Tenant;
use RuntimeException;

/**
 * Jurnal berpasangan yang diturunkan dari catatan sumber (transaksi, aset, utang, investasi).
 * Tidak disimpan terpisah, sehingga laporan tidak pernah berbeda dari catatan aslinya.
 * Semua nilai dalam sen (bilangan bulat). Debit positif, kredit negatif.
 */
class Journal
{
    public Coa $coa;

    /** @var array<int, object{date:string, no:int, text:string, activity:string, flow:string, lines:array<string,int>, person:?string}> */
    public array $entries = [];

    public function __construct(Household $home)
    {
        $this->coa = new Coa($home);
        $this->opening($home);
        $this->transactions($home);
        $this->assets($home);
        $this->debts($home);
        $this->investments($home);
        usort($this->entries, fn ($a, $b) => [$a->date, $a->activity !== 'opening'] <=> [$b->date, $b->activity !== 'opening']);
        foreach ($this->entries as $i => $e) {
            $e->no = $i + 1;
        }
    }

    public static function cents(float|string|null $v): int
    {
        return (int) round((float) $v * 100);
    }

    /** @param array<int, array{0:string,1:int}> $lines */
    private function add(string $date, string $text, string $activity, string $flow, array $lines, ?string $person = null): void
    {
        $merged = [];
        foreach ($lines as [$code, $amount]) {
            $merged[$code] = ($merged[$code] ?? 0) + $amount;
        }
        $merged = array_filter($merged);
        if (! $merged) {
            return;
        }
        if (array_sum($merged) !== 0) {
            throw new RuntimeException("Jurnal tidak seimbang: $text ($date)");
        }
        $this->entries[] = (object) ['date' => $date, 'no' => 0, 'text' => $text, 'activity' => $activity, 'flow' => $flow, 'lines' => $merged, 'person' => $person];
    }

    private function opening(Household $home): void
    {
        $first = Transaction::where('household_id', $home->id)->min('date');
        $first = $first ? substr($first, 0, 10) : null;
        foreach ($home->accounts()->get() as $a) {
            $date = min(array_filter([$first, $home->openingDate()?->toDateString() ?? $a->created_at->toDateString()]));
            $v = self::cents($a->opening_balance);
            $this->add($date, "Saldo awal {$a->name}", 'opening', 'Saldo awal rekening', [[$this->coa->byAccount[$a->id], $v], [Coa::CAPITAL, -$v]]);
        }
        foreach (LedgerAccount::where('household_id', $home->id)->where('is_system', false)->with('ledger')->get() as $a) {
            $sign = $a->type === 'asset' ? 1 : -1;
            $v = $sign * self::cents($a->opening_balance);
            $date = min(array_filter([$first, $home->openingDate()?->toDateString() ?? $a->created_at->toDateString()]));
            $this->add($date, "Saldo awal {$a->name}", 'opening', 'Saldo awal akun', [[$a->code, $v], [Coa::CAPITAL, -$v]]);
            foreach ($a->ledger as $t) {
                $v = self::cents($t->amount) * ($t->type === 'capital_in' ? 1 : -1);
                $this->add($t->date->toDateString(), $t->description, $a->type === 'asset' ? 'investing' : 'financing', $a->name, [[$this->coa->byAccount[$t->account_id], $v], [$a->code, -$v]]);
            }
        }
    }

    private function transactions(Household $home): void
    {
        $rows = Transaction::where('household_id', $home->id)->where(fn ($q) => $q->whereIn('type', ['income', 'expense', 'transfer'])->orWhere('source_type', 'private_transfer'))->orderBy('date')->orderBy('id')->toBase()
            ->get(['date', 'type', 'account_id', 'to_account_id', 'category_id', 'beneficiary_id', 'amount', 'description']);
        foreach ($rows as $t) {
            $v = self::cents($t->amount);
            $account = $this->coa->byAccount[$t->account_id];
            $date = substr($t->date, 0, 10);
            if (str_starts_with($t->type, 'capital')) {
                $v = $t->type === 'capital_in' ? $v : -$v;
                // Di pembukuan pribadi arahnya terbalik, jadi keterangannya mengikuti pembukuan yang dibuka.
                $flow = $v > 0 ? 'Dana masuk dari pembukuan lain' : 'Dana ke rekening pribadi';
                $this->add($date, $t->description ?: $flow, 'financing', $v < 0 && Tenant::privateTo() ? 'Dana ke pembukuan lain' : $flow, [[$account, $v], [Coa::PRIVATE, -$v]]);

                continue;
            }
            if ($t->type === 'transfer') {
                $to = $this->coa->byAccount[$t->to_account_id];
                $toCash = $this->coa->isCash($to);
                $this->add($date, $t->description ?: 'Transfer antar rekening', 'financing', $toCash ? 'Penarikan dari kartu kredit & paylater' : 'Pembayaran kartu kredit & paylater', [[$to, $v], [$account, -$v]]);

                continue;
            }
            // Transaksi tanpa kategori tidak dibuat aplikasi, tetapi bisa datang dari impor SQL.
            $category = $this->coa->byCategory[$t->category_id] ?? $this->coa->fallback($t->type);
            $sign = $t->type === 'income' ? 1 : -1;
            $this->add($date, $t->description ?: $this->coa->accounts[$category]->name, 'operating', $category, [[$account, $sign * $v], [$category, -$sign * $v]], $t->beneficiary_id);
        }
    }

    /** Rekening yang dipakai sebuah catatan, atau modal bila barangnya sudah dimiliki/diselesaikan di luar aplikasi. */
    private function funding(?string $accountId): string
    {
        return $accountId ? $this->coa->byAccount[$accountId] : Coa::CAPITAL;
    }

    private function assets(Household $home): void
    {
        foreach (Asset::where('household_id', $home->id)->with(['depreciations', 'valuations', 'ledger'])->get() as $a) {
            $code = Coa::ASSET[$a->type];
            $accumulatedCode = Coa::DEPRECIATION[$a->type];
            $cost = self::cents($a->cost);
            $this->add($a->acquired_at->toDateString(), "Perolehan {$a->name}", 'investing', 'Pembelian aset tetap', [[$code, $cost], [$this->funding($a->account_id), -$cost]]);
            $accumulated = 0;
            foreach ($a->depreciations as $d) {
                $v = self::cents($d->amount);
                $accumulated += $v;
                $this->add($d->date->toDateString(), "Penyusutan {$a->name} ke-{$d->sequence}", 'none', '', [[Coa::DEPRECIATION_EXPENSE, $v], [$accumulatedCode, -$v]]);
            }
            $carrying = $cost;
            foreach ($a->valuations->sortBy('date') as $r) {
                $change = self::cents($r->value) - $carrying;
                $carrying += $change;
                $this->add($r->date->toDateString(), "Penilaian kembali {$a->name}", 'none', '', [[$code, $change], [Coa::REVALUATION, -$change]]);
            }
            if ($a->sold_at) {
                $price = self::cents($a->sold_price);
                $gain = $price - ($carrying - $accumulated);
                $in = $a->ledger->firstWhere('type', 'capital_in')?->account_id;
                $this->add($a->sold_at->toDateString(), "Penjualan {$a->name}", 'investing', 'Penjualan aset tetap', [
                    [$this->funding($in), $price], [$accumulatedCode, $accumulated], [$code, -$carrying], [$gain >= 0 ? Coa::ASSET_GAIN : Coa::ASSET_LOSS, -$gain],
                ]);
            }
        }
    }

    private function debts(Household $home): void
    {
        foreach (Debt::where('household_id', $home->id)->with('payments')->get() as $d) {
            $payable = $d->direction === 'payable';
            $sign = $payable ? 1 : -1;
            $code = $payable ? Coa::DEBT[$d->type] : Coa::RECEIVABLE;
            $activity = $payable ? 'financing' : 'investing';
            $v = self::cents($d->initial_balance);
            $this->add($d->start_date->toDateString(), ($payable ? 'Utang ' : 'Piutang ').$d->name, $activity, $payable ? 'Penerimaan pinjaman' : 'Pemberian piutang', [[$this->funding($d->account_id), $sign * $v], [$code, -$sign * $v]]);
            foreach ($d->payments as $p) {
                $v = self::cents($p->principal);
                $this->add($p->date->toDateString(), "Pokok {$d->name}", $activity, $payable ? 'Pembayaran pokok utang' : 'Penerimaan piutang', [[$code, $sign * $v], [$this->coa->byAccount[$p->account_id], -$sign * $v]]);
            }
        }
    }

    private function investments(Household $home): void
    {
        foreach (Investment::where('household_id', $home->id)->with(['trades', 'prices'])->get() as $i) {
            $code = Coa::INVESTMENT[$i->type];
            $qty = $avg = 0.0;
            $price = 0.0;
            $book = $unrealized = 0;
            $events = [];
            // Dividen, kupon, dan bunga sudah dijurnal sebagai pemasukan biasa.
            foreach ($i->trades->where('side', '!=', 'income') as $t) {
                $events[$t->date->toDateString()]['trades'][$t->id] = $t;
            }
            foreach ($i->prices as $p) {
                $events[$p->date->toDateString()]['price'] = $p->price;
            }
            ksort($events);
            foreach ($events as $date => $e) {
                $trades = $e['trades'] ?? [];
                ksort($trades);
                foreach ($trades as $t) {
                    if ($t->side === 'buy') {
                        $total = self::cents($t->quantity * $t->price + $t->fee);
                        $avg = ($qty * $avg + $t->quantity * $t->price + $t->fee) / ($qty + $t->quantity);
                        $qty += $t->quantity;
                        $book += $total;
                        $this->add($date, "Beli {$i->name}", 'investing', 'Pembelian investasi', [[$code, $total], [$this->funding($t->account_id), -$total]]);

                        continue;
                    }
                    $total = self::cents($t->quantity * $t->price - $t->fee);
                    $qty = max(0.0, $qty - $t->quantity);
                    $cost = $qty < 1e-6 ? $book : min($book, self::cents($t->quantity * $avg));
                    $book -= $cost;
                    $gain = $total - $cost;
                    $this->add($date, "Jual {$i->name}", 'investing', 'Penjualan investasi', [[$this->funding($t->account_id), $total], [$code, -$cost], [$gain >= 0 ? Coa::INVESTMENT_GAIN : Coa::INVESTMENT_LOSS, -$gain]]);
                }
                $price = $e['price'] ?? $price;
                $now = self::cents(round($qty, 8) * $price) - $book;
                $this->add($date, "Perubahan harga pasar {$i->name}", 'none', '', [[$code, $now - $unrealized], [Coa::UNREALIZED, $unrealized - $now]]);
                $unrealized = $now;
            }
        }
    }

    /** @return array<string, int> saldo per kode akun, debit positif */
    public function balances(?string $from, string $to): array
    {
        $sum = [];
        foreach ($this->entries as $e) {
            if ($e->date > $to || ($from && $e->date < $from)) {
                continue;
            }
            foreach ($e->lines as $code => $v) {
                $sum[$code] = ($sum[$code] ?? 0) + $v;
            }
        }
        ksort($sum);

        return $sum;
    }

    /** Bagan akun tanpa akun bawaan yang sudah dihapus pengguna. Yang ternyata dipakai tetap tampil. */
    public function visible(): array
    {
        $used = array_flip($this->balancesTouched()) + array_flip(array_filter(array_column($this->coa->accounts, 'parent')));

        return array_filter($this->coa->accounts, fn ($a) => empty($a->hidden) || isset($used[$a->code]));
    }

    /** Alasan akun bawaan tidak bisa dihapus, atau null bila boleh. */
    public function locked(string $code): ?string
    {
        return match (true) {
            $code[0] === '3' => 'Akun ini diisi otomatis supaya posisi keuangan selalu seimbang, jadi tidak bisa dihapus.',
            count($this->coa->family($code)) > 1 => 'Akun ini masih punya rincian. Hapus rinciannya dahulu.',
            in_array($code, $this->balancesTouched(), true) => 'Akun ini sudah punya catatan. Hapus catatannya dahulu supaya laporan tetap benar.',
            default => null,
        };
    }

    /** @return string[] kode akun yang pernah dipakai */
    public function balancesTouched(): array
    {
        $codes = [];
        foreach ($this->entries as $e) {
            $codes += $e->lines;
        }

        return array_keys($codes);
    }
}
