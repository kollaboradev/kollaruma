<?php

namespace App\Services\Accounting;

use App\Models\Asset;
use App\Models\Debt;
use App\Models\Investment;
use App\Models\Household;
use App\Services\Consultant\Consultant;
use App\Services\CreditBills;
use App\Support\Labels;
use Illuminate\Support\Carbon;

/**
 * Menyusun setiap laporan menjadi tabel sederhana: kolom, baris, dan jenis baris.
 * Tampilan layar, cetak, dan Excel memakai susunan yang sama.
 */
class Reports
{
    /** slug => [judul, penjelasan singkat, ikon, kelompok] */
    public const LIST = [
        'posisi-keuangan' => ['Laporan posisi keuangan', 'Aset, liabilitas, dan ekuitas pada satu tanggal', 'landmark', 'Laporan utama'],
        'laba-rugi' => ['Laporan laba rugi', 'Pendapatan dikurangi beban, beserta perubahan nilai aset', 'trending-up', 'Laporan utama'],
        'arus-kas' => ['Laporan arus kas', 'Uang masuk dan keluar: operasi, investasi, pendanaan', 'arrow-left-right', 'Laporan utama'],
        'perubahan-ekuitas' => ['Laporan perubahan ekuitas', 'Penyebab kekayaan bersih naik atau turun', 'layers', 'Laporan utama'],
        'analisa-keuangan' => ['Analisa keuangan', 'ROI, ROE, rasio tabungan, utang, dan saran tindakan', 'heart-pulse', 'Laporan utama'],
        'catatan' => ['Catatan atas laporan keuangan', 'Kebijakan pencatatan yang dipakai', 'book-open', 'Laporan utama'],
        'neraca-saldo' => ['Neraca saldo', 'Saldo dan mutasi semua akun', 'receipt', 'Buku dan jurnal'],
        'buku-besar' => ['Buku besar', 'Rincian mutasi per akun', 'book-open', 'Buku dan jurnal'],
        'jurnal-umum' => ['Jurnal umum', 'Semua ayat jurnal menurut tanggal', 'copy', 'Buku dan jurnal'],
        'bagan-akun' => ['Bagan akun (COA)', 'Daftar kode akun yang dipakai', 'tags', 'Buku dan jurnal'],
        'daftar-aset' => ['Daftar aset tetap', 'Harga perolehan, penyusutan, dan nilai buku', 'package', 'Daftar rincian'],
        'daftar-investasi' => ['Daftar investasi', 'Modal, nilai pasar, dan untung/rugi', 'trending-up', 'Daftar rincian'],
        'rincian-investasi' => ['Rincian pembelian investasi', 'Merek, tanggal, jumlah, harga beli, dan nilai saat ini tiap pembelian', 'gem', 'Daftar rincian'],
        'daftar-utang' => ['Daftar utang', 'Pokok, pembayaran, dan sisa', 'hand-coins', 'Daftar rincian'],
        'daftar-paylater' => ['Rincian kartu kredit & paylater', 'Harga belanja, yang sudah dibayar, bunga, dan sisa tagihan', 'credit-card', 'Daftar rincian'],
        'daftar-piutang' => ['Daftar piutang', 'Uang yang dipinjam orang lain', 'hand-coins', 'Daftar rincian'],
        'realisasi-anggaran' => ['Realisasi anggaran', 'Anggaran dibanding pengeluaran', 'chart-pie', 'Daftar rincian'],
        'per-anggota' => ['Pengeluaran per anggota keluarga', 'Kategori dibagi menurut peruntukan', 'users', 'Daftar rincian'],
    ];

    private Journal $journal;

    private Coa $coa;

    private string $beforeFrom;

    /** Periode pembanding dengan panjang bulan yang sama, tepat sebelum periode ini. */
    private string $prevFrom;

    public function __construct(private Household $home, private string $from, private string $to)
    {
        $this->journal = new Journal($home);
        $this->coa = $this->journal->coa;
        $start = Carbon::parse($from);
        $months = (int) $start->diffInMonths(Carbon::parse($to)->startOfMonth()) + 1;
        $this->beforeFrom = $start->copy()->subDay()->toDateString();
        $this->prevFrom = $start->copy()->subMonths($months)->toDateString();
    }

    /** @return array{title:string, subtitle:string, columns:array, rows:array, notes:array} */
    public function make(string $slug, ?string $account = null): array
    {
        $method = lcfirst(str_replace(' ', '', ucwords(str_replace('-', ' ', $slug))));
        $r = $slug === 'buku-besar' ? $this->bukuBesar($account) : $this->$method();
        $asOf = in_array($slug, ['posisi-keuangan', 'daftar-aset', 'daftar-investasi', 'rincian-investasi', 'daftar-utang', 'daftar-paylater', 'daftar-piutang']);

        return $r + [
            'slug' => $slug, 'title' => self::LIST[$slug][0], 'notes' => [],
            'subtitle' => in_array($slug, ['bagan-akun', 'catatan']) ? '' : ($asOf ? 'Per '.self::day($this->to) : 'Periode '.self::day($this->from).' sampai '.self::day($this->to)),
        ];
    }

    private static function day(string $d): string
    {
        return Carbon::parse($d)->translatedFormat('j F Y');
    }

    private static function row(array $cells, string $kind = '', int $indent = 0, ?string $url = null): array
    {
        return compact('cells', 'kind', 'indent', 'url');
    }

    private static function columns(string ...$defs): array
    {
        return array_map(function ($d) {
            [$type, $label] = explode(':', $d, 2);

            return compact('type', 'label');
        }, $defs);
    }

    private function ledgerUrl(string $code): string
    {
        return route('reports.show', ['slug' => 'buku-besar', 'akun' => $code, 'from' => substr($this->from, 0, 7), 'to' => substr($this->to, 0, 7)]);
    }

    /**
     * Baris akun dengan subtotal kelompok. $sets berisi satu atau lebih kumpulan saldo untuk kolom pembanding.
     *
     * @return array{0:array, 1:array<int,int>} baris dan jumlah per kolom
     */
    private function lines(callable $filter, array $sets, int $sign, int $indent = 1): array
    {
        $value = fn (string $code) => array_map(fn ($s) => $sign * ($s[$code] ?? 0), $sets);
        $rows = [];
        $total = array_fill(0, count($sets), 0);
        foreach ($this->coa->accounts as $a) {
            if ($a->parent || ! $filter($a)) {
                continue;
            }
            $children = array_filter($this->coa->family($a->code), fn ($c) => $c !== $a->code && array_filter($value($c)));
            $own = $value($a->code);
            $sum = $own;
            foreach ($children as $c) {
                $sum = array_map(fn ($x, $y) => $x + $y, $sum, $value($c));
            }
            if (! $children && ! array_filter($own)) {
                continue;
            }
            $total = array_map(fn ($x, $y) => $x + $y, $total, $sum);
            $cells = fn (string $code, string $name, array $v) => [$code, $name, ...array_map(fn ($x) => $x / 100, $v)];
            $rows[] = self::row($cells($a->code, $a->name, $sum), $children ? 'group' : '', $indent, $this->ledgerUrl($a->code));
            foreach ($children as $c) {
                $rows[] = self::row($cells($c, $this->coa->accounts[$c]->name, $value($c)), '', $indent + 1, $this->ledgerUrl($c));
            }
            if ($children && array_filter($own)) {
                $rows[] = self::row($cells($a->code, 'Tanpa rincian', $own), '', $indent + 1, $this->ledgerUrl($a->code));
            }
        }

        return [$rows, $total];
    }

    private static function sum(string $label, array $values, string $kind = 'total'): array
    {
        return self::row(['', $label, ...array_map(fn ($v) => $v / 100, $values)], $kind);
    }

    private static function plus(array ...$sets): array
    {
        return array_map(fn (...$v) => array_sum($v), ...$sets);
    }

    private static function minus(array $a, array $b): array
    {
        return array_map(fn ($x, $y) => $x - $y, $a, $b);
    }

    private function surplus(array $balances): int
    {
        $sum = 0;
        foreach ($balances as $code => $v) {
            if (in_array($this->coa->accounts[$code]->type, ['income', 'expense'])) {
                $sum -= $v;
            }
        }

        return $sum;
    }

    private function posisiKeuangan(): array
    {
        $sets = [$this->journal->balances(null, $this->to), $this->journal->balances(null, $this->beforeFrom)];
        $rows = [];
        $totals = [];
        foreach (['asset' => ['Aset', ['Aset lancar', 'Investasi', 'Aset tetap'], 1], 'liability' => ['Liabilitas', ['Liabilitas jangka pendek', 'Liabilitas jangka panjang'], -1]] as $type => [$title, $sections, $sign]) {
            $rows[] = self::row(['', $title], 'head');
            $totals[$type] = [0, 0];
            foreach ($sections as $section) {
                [$lines, $sum] = $this->lines(fn ($a) => $a->type === $type && $a->section === $section, $sets, $sign);
                if ($lines) {
                    array_push($rows, self::row(['', $section], 'sub'), ...$lines, ...[self::sum('Jumlah '.mb_strtolower($section), $sum)]);
                }
                $totals[$type] = self::plus($totals[$type], $sum);
            }
            $rows[] = self::sum('Jumlah '.mb_strtolower($title), $totals[$type], 'grand');
        }
        [$lines, $equity] = $this->lines(fn ($a) => in_array($a->type, ['equity', 'oci']), $sets, -1);
        $before = [$this->surplus($sets[1]), $this->surplus($this->journal->balances(null, Carbon::parse($this->prevFrom)->subDay()->toDateString()))];
        $current = [$this->surplus($sets[0]) - $before[0], $this->surplus($sets[1]) - $before[1]];
        array_push($rows, self::row(['', 'Ekuitas (kekayaan bersih)'], 'head'), ...$lines);
        $rows[] = self::row([Coa::RETAINED, 'Saldo surplus awal periode', $before[0] / 100, $before[1] / 100], '', 1);
        $rows[] = self::row(['', 'Surplus periode berjalan', $current[0] / 100, $current[1] / 100], '', 1);
        $equity = self::plus($equity, $before, $current);
        $rows[] = self::sum('Jumlah ekuitas', $equity, 'grand');
        $rows[] = self::sum('Jumlah liabilitas dan ekuitas', self::plus($totals['liability'], $equity), 'grand');

        return ['columns' => self::columns('code:Kode', 'text:Akun', 'money:'.Carbon::parse($this->to)->translatedFormat('j M Y'), 'money:'.Carbon::parse($this->beforeFrom)->translatedFormat('j M Y')), 'rows' => $rows];
    }

    private function labaRugi(): array
    {
        $sets = [$this->journal->balances($this->from, $this->to), $this->journal->balances($this->prevFrom, $this->beforeFrom)];
        $rows = [];
        $block = function (string $section, int $sign, string $title) use ($sets, &$rows) {
            [$lines, $sum] = $this->lines(fn ($a) => $a->section === $section, $sets, $sign);
            if ($lines) {
                array_push($rows, self::row(['', $title], 'head'), ...$lines, ...[self::sum('Jumlah '.mb_strtolower($title), $sum)]);
            }

            return $sum;
        };
        $income = $block('Pendapatan', -1, 'Pendapatan');
        $expense = $block('Beban', 1, 'Beban rumah tangga');
        $operating = self::minus($income, $expense);
        $rows[] = self::sum('Surplus operasional', $operating, 'grand');
        $otherIn = $block('Pendapatan lain-lain', -1, 'Pendapatan lain-lain');
        $otherOut = $block('Beban lain-lain', 1, 'Beban lain-lain');
        $net = self::minus(self::plus($operating, $otherIn), $otherOut);
        $rows[] = self::sum('Surplus (defisit) bersih', $net, 'grand');
        [$lines, $oci] = $this->lines(fn ($a) => $a->type === 'oci', $sets, -1);
        if ($lines) {
            array_push($rows, self::row(['', 'Di luar laba rugi: perubahan nilai yang belum terealisasi'], 'head'), ...$lines, ...[self::sum('Jumlah penghasilan komprehensif lain', $oci)]);
        }
        $rows[] = self::sum('Jumlah laba rugi komprehensif', self::plus($net, $oci), 'grand');

        return ['columns' => self::columns('code:Kode', 'text:Akun', 'money:Periode ini', 'money:Periode sebelumnya'), 'rows' => $rows,
            'notes' => ['Periode sebelumnya: '.self::day($this->prevFrom).' sampai '.self::day($this->beforeFrom).'.', 'Kenaikan atau penurunan harga investasi tidak menambah surplus bersih sebelum investasinya dijual.']];
    }

    private function perubahanEkuitas(): array
    {
        $before = $this->journal->balances(null, $this->beforeFrom);
        $change = $this->journal->balances($this->from, $this->to);
        $cols = fn (array $b) => [-array_sum(array_filter($b, fn ($c) => $this->coa->accounts[$c]->type === 'equity', ARRAY_FILTER_USE_KEY)), $this->surplus($b), -(($b[Coa::REVALUATION] ?? 0) + ($b[Coa::UNREALIZED] ?? 0))];
        $row = fn (string $label, array $v, string $kind = '') => self::row([$label, ...array_map(fn ($x) => $x / 100, [...$v, array_sum($v)])], $kind);
        $a = $cols($before);
        [$capital, $surplus, $oci] = $cols($change);

        return ['columns' => self::columns('text:Uraian', 'money:Modal awal', 'money:Saldo surplus', 'money:Komprehensif lain', 'money:Jumlah'), 'rows' => [
            $row('Saldo awal periode', $a, 'total'),
            $row('Saldo awal dan modal yang didaftarkan', [$capital, 0, 0]),
            $row('Surplus (defisit) bersih', [0, $surplus, 0]),
            $row('Perubahan nilai aset dan investasi', [0, 0, $oci]),
            $row('Saldo akhir periode', self::plus($a, [$capital, $surplus, $oci]), 'grand'),
        ]];
    }

    private function arusKas(): array
    {
        $flows = ['operating' => [], 'investing' => [], 'financing' => []];
        $begin = $registered = 0;
        foreach ($this->journal->entries as $e) {
            if ($e->date > $this->to) {
                continue;
            }
            $cash = 0;
            foreach ($e->lines as $code => $v) {
                $cash += $this->coa->isCash($code) ? $v : 0;
            }
            if (! $cash) {
                continue;
            }
            if ($e->date < $this->from) {
                $begin += $cash;
            } elseif ($e->activity === 'opening') {
                $registered += $cash;
            } else {
                $flows[$e->activity][$e->flow] = ($flows[$e->activity][$e->flow] ?? 0) + $cash;
            }
        }
        $rows = [];
        $net = 0;
        foreach (['operating' => 'Aktivitas operasi', 'investing' => 'Aktivitas investasi', 'financing' => 'Aktivitas pendanaan'] as $k => $title) {
            $rows[] = self::row(['', 'Arus kas dari '.mb_strtolower($title)], 'head');
            // Uang keluar ditulis positif di kelompok Pembayaran, lalu dikurangkan di jumlah kas bersih.
            foreach ([['income', 1, 'Penerimaan'], ['expense', -1, 'Pembayaran']] as [$type, $sign, $label]) {
                if ($k === 'operating') {
                    $set = array_filter($flows[$k], fn ($c) => $this->coa->accounts[$c]->type === $type, ARRAY_FILTER_USE_KEY);
                    [$lines, $sum] = $this->lines(fn ($a) => $a->type === $type, [$set], $sign);
                } else {
                    $set = array_filter($flows[$k], fn ($v) => $v * $sign > 0);
                    $lines = array_map(fn ($name, $v) => self::row(['', $name, abs($v) / 100], '', 1), array_keys($set), $set);
                    $sum = [abs(array_sum($set))];
                }
                if ($lines) {
                    array_push($rows, self::row(['', $label], 'sub'), ...$lines, ...[self::sum('Jumlah '.mb_strtolower($label), $sum)]);
                }
            }
            $sum = array_sum($flows[$k]);
            $net += $sum;
            $rows[] = self::sum('Kas bersih dari '.mb_strtolower($title), [$sum], 'grand');
        }
        $rows[] = self::sum('Kenaikan (penurunan) kas', [$net]);
        $rows[] = self::sum('Kas dan setara kas awal periode', [$begin], '');
        if ($registered) {
            $rows[] = self::sum('Saldo awal rekening yang baru didaftarkan', [$registered], '');
        }
        $rows[] = self::sum('Kas dan setara kas akhir periode', [$begin + $registered + $net], 'grand');

        return ['columns' => self::columns('code:Kode', 'text:Uraian', 'money:Jumlah'), 'rows' => $rows,
            'notes' => ['Metode langsung. Kas bersih = penerimaan dikurangi pembayaran. Kas dan setara kas terdiri dari kas, bank, e-wallet, dan tabungan. Belanja dengan kartu kredit masuk arus kas saat tagihannya dibayar.']];
    }

    private function neracaSaldo(): array
    {
        $before = $this->journal->balances(null, $this->beforeFrom);
        $debit = $credit = [];
        foreach ($this->journal->entries as $e) {
            if ($e->date >= $this->from && $e->date <= $this->to) {
                foreach ($e->lines as $code => $v) {
                    $v > 0 ? $debit[$code] = ($debit[$code] ?? 0) + $v : $credit[$code] = ($credit[$code] ?? 0) - $v;
                }
            }
        }
        $rows = [];
        $sum = [0, 0, 0, 0, 0];
        foreach ($this->coa->accounts as $code => $a) {
            $b = $before[$code] ?? 0;
            $d = $debit[$code] ?? 0;
            $c = $credit[$code] ?? 0;
            if (! $b && ! $d && ! $c) {
                continue;
            }
            $end = $b + $d - $c;
            $v = [$b, $d, $c, max(0, $end), max(0, -$end)];
            $sum = self::plus($sum, $v);
            $rows[] = self::row([$code, $a->name, ...array_map(fn ($x) => $x / 100, $v)], '', 0, $this->ledgerUrl($code));
        }
        $rows[] = self::sum('Jumlah', $sum, 'grand');

        return ['columns' => self::columns('code:Kode', 'text:Akun', 'money:Saldo awal', 'money:Mutasi debit', 'money:Mutasi kredit', 'money:Akhir debit', 'money:Akhir kredit'), 'rows' => $rows,
            'notes' => ['Saldo awal bertanda minus berarti saldo kredit. Akun pendapatan dan beban ditampilkan kumulatif sejak pencatatan dimulai.']];
    }

    /** Kode akun yang punya mutasi, untuk pilihan di layar. */
    public function usedAccounts(): array
    {
        $used = [];
        foreach ($this->journal->balancesTouched() as $code) {
            $used[$code] = $this->coa->accounts[$code]->name;
            if ($p = $this->coa->accounts[$code]->parent) {
                $used[$p] = $this->coa->accounts[$p]->name;
            }
        }
        ksort($used);

        return $used;
    }

    private function bukuBesar(?string $account): array
    {
        $codes = $account && isset($this->coa->accounts[$account]) ? $this->coa->family($account) : array_keys($this->coa->accounts);
        $lines = [];
        $opening = [];
        foreach ($this->journal->entries as $e) {
            if ($e->date > $this->to) {
                continue;
            }
            foreach ($e->lines as $code => $v) {
                if ($e->date < $this->from) {
                    $opening[$code] = ($opening[$code] ?? 0) + $v;
                } else {
                    $lines[$code][] = [$e, $v];
                }
            }
        }
        $rows = [];
        foreach ($codes as $code) {
            if (! isset($lines[$code]) && empty($opening[$code])) {
                continue;
            }
            $a = $this->coa->accounts[$code];
            $sign = $a->debit ? 1 : -1;
            $balance = $opening[$code] ?? 0;
            $rows[] = self::row(['', '', "$code {$a->name}"], 'head');
            $rows[] = self::row([$this->from, '', 'Saldo awal', null, null, $sign * $balance / 100], '');
            $d = $c = 0;
            foreach ($lines[$code] ?? [] as [$e, $v]) {
                $balance += $v;
                $v > 0 ? $d += $v : $c -= $v;
                $rows[] = self::row([$e->date, $e->no, $e->text, $v > 0 ? $v / 100 : null, $v < 0 ? -$v / 100 : null, $sign * $balance / 100]);
            }
            $rows[] = self::row([$this->to, '', 'Saldo akhir', $d / 100, $c / 100, $sign * $balance / 100], 'total');
        }

        return ['columns' => self::columns('date:Tanggal', 'text:No. jurnal', 'text:Keterangan', 'money:Debit', 'money:Kredit', 'money:Saldo'), 'rows' => $rows,
            'notes' => ['Saldo mengikuti saldo normal akun: debit untuk aset dan beban, kredit untuk liabilitas, ekuitas, dan pendapatan.']];
    }

    private function jurnalUmum(): array
    {
        $rows = [];
        $d = $c = 0;
        foreach ($this->journal->entries as $e) {
            if ($e->date < $this->from || $e->date > $this->to) {
                continue;
            }
            $rows[] = self::row([$e->date, $e->no, '', $e->text], 'sub');
            arsort($e->lines);
            foreach ($e->lines as $code => $v) {
                $v > 0 ? $d += $v : $c -= $v;
                $rows[] = self::row(['', '', $code, $this->coa->accounts[$code]->name, $v > 0 ? $v / 100 : null, $v < 0 ? -$v / 100 : null], '', $v > 0 ? 0 : 1);
            }
        }
        $rows[] = self::row(['', '', '', 'Jumlah', $d / 100, $c / 100], 'grand');

        return ['columns' => self::columns('date:Tanggal', 'text:No.', 'code:Kode', 'text:Akun dan keterangan', 'money:Debit', 'money:Kredit'), 'rows' => $rows];
    }

    private function baganAkun(): array
    {
        $rows = [];
        $type = null;
        foreach ($this->journal->visible() as $a) {
            $group = $a->type === 'oci' ? 'equity' : $a->type;
            if ($group !== $type) {
                $type = $group;
                $rows[] = self::row(['', Coa::TYPES[$type]], 'head');
            }
            $contra = str_starts_with($a->code, '1-39');
            $rows[] = self::row([$a->code, $a->name, $a->section, $a->debit && ! $contra ? 'Debit' : 'Kredit'], $a->parent ? '' : 'group', $a->parent ? 2 : 1);
        }

        return ['columns' => self::columns('code:Kode', 'text:Nama akun', 'text:Kelompok laporan', 'text:Saldo normal'), 'rows' => $rows,
            'notes' => ['Akun bisa ditambah dan diubah di menu Akun & saldo awal. Rincian kas, bank, e-wallet, dan kartu kredit mengikuti menu Rekening.']];
    }

    private function daftarAset(): array
    {
        $rows = [];
        $sum = [0, 0, 0];
        $assets = Asset::where('household_id', $this->home->id)->whereDate('acquired_at', '<=', $this->to)
            ->where(fn ($q) => $q->whereNull('sold_at')->orWhereDate('sold_at', '>', $this->to))
            ->with(['depreciations', 'valuations'])->orderBy('type')->orderBy('acquired_at')->get();
        foreach ($assets->groupBy('type') as $type => $items) {
            $rows[] = self::row([Labels::ASSET[$type]], 'head');
            foreach ($items as $a) {
                $gross = (float) ($a->valuations->filter(fn ($v) => $v->date->toDateString() <= $this->to)->sortByDesc('date')->first()?->value ?? $a->cost);
                $dep = round((float) $a->depreciations->filter(fn ($d) => $d->date->toDateString() <= $this->to)->sum('amount'), 2);
                $v = [$gross, $dep, round($gross - $dep, 2)];
                $sum = self::plus($sum, $v);
                $rows[] = self::row([$a->name, $a->acquired_at->toDateString(), Labels::METHOD[$a->method], $a->useful_life_months, (float) $a->cost, ...$v], '', 1, route('assets.show', $a->id));
            }
        }
        $rows[] = self::row(['Jumlah', '', '', null, (float) $assets->sum('cost'), ...$sum], 'grand');

        return ['columns' => self::columns('text:Aset', 'date:Tanggal perolehan', 'text:Metode', 'number:Umur (bulan)', 'money:Harga perolehan', 'money:Nilai tercatat bruto', 'money:Akumulasi penyusutan', 'money:Nilai buku'), 'rows' => $rows,
            'notes' => ['Nilai tercatat bruto sama dengan harga perolehan, kecuali aset yang nilainya diperbarui manual.']];
    }

    private function daftarInvestasi(): array
    {
        $rows = [];
        $total = [0, 0, 0];
        foreach (Investment::where('household_id', $this->home->id)->with(['trades', 'prices'])->orderBy('type')->orderBy('name')->get() as $i) {
            $qty = $avg = 0.0;
            foreach ($i->trades->filter(fn ($t) => $t->date->toDateString() <= $this->to)->sortBy([['date', 'asc'], ['id', 'asc']]) as $t) {
                if ($t->side === 'buy') {
                    $avg = ($qty * $avg + $t->quantity * $t->price + $t->fee) / ($qty + $t->quantity);
                    $qty += $t->quantity;
                } else {
                    $qty = max(0.0, $qty - $t->quantity);
                }
            }
            if ($qty < 1e-6) {
                continue;
            }
            $price = (float) $i->prices->filter(fn ($p) => $p->date->toDateString() <= $this->to)->last()?->price;
            $v = [round($qty * $avg, 2), round($qty * $price, 2)];
            $v[] = round($v[1] - $v[0], 2);
            $total = self::plus($total, $v);
            $rows[] = self::row([$i->name, Labels::INVESTMENT[$i->type], $i->platform ?? '', $qty, round($avg, 4), $price, ...$v, $v[0] > 0 ? round($v[2] / $v[0] * 100, 2) : 0], '', 0, route('investments.show', $i->id));
        }
        $rows[] = self::row(['Jumlah', '', '', null, null, null, ...$total, $total[0] > 0 ? round($total[2] / $total[0] * 100, 2) : 0], 'grand');

        return ['columns' => self::columns('text:Investasi', 'text:Jenis', 'text:Platform', 'number:Unit', 'money:Harga rata-rata', 'money:Harga pasar', 'money:Modal', 'money:Nilai pasar', 'money:Naik/turun', 'number:%'), 'rows' => $rows, 'notes' => [self::VALUE_NOTE]];
    }

    private const VALUE_NOTE = 'Naik turun di laporan ini belum terealisasi dan tidak masuk laba rugi sebelum investasinya dijual. Nilai emas memakai harga jual kembali.';

    private function rincianInvestasi(): array
    {
        $rows = [];
        $total = [0, 0, 0];
        foreach (Investment::where('household_id', $this->home->id)->with(['trades', 'prices'])->orderBy('type')->orderBy('name')->get() as $i) {
            $price = (float) $i->prices->filter(fn ($p) => $p->date->toDateString() <= $this->to)->last()?->price;
            foreach ($i->lots($this->to, $price) as $l) {
                if ($l->quantity <= 0) {
                    continue;
                }
                $v = [$l->cost, $l->value, $l->gain];
                $total = self::plus($total, $v);
                $rows[] = self::row([$l->trade->date->toDateString(), $i->name, $i->detail(), $l->quantity, Labels::UNIT[$i->type] ?? '', round($l->trade->price, 4), $price, ...$v, $v[0] > 0 ? round($v[2] / $v[0] * 100, 2) : 0], '', 0, route('investments.show', $i->id));
            }
        }
        $rows[] = self::row(['', 'Jumlah', '', null, '', null, null, ...array_map(fn ($x) => round($x, 2), $total), $total[0] > 0 ? round($total[2] / $total[0] * 100, 2) : 0], 'grand');

        return ['columns' => self::columns('date:Tanggal beli', 'text:Investasi', 'text:Merek atau jenis', 'number:Jumlah', 'text:Satuan', 'money:Harga beli', 'money:Harga sekarang', 'money:Total beli', 'money:Nilai sekarang', 'money:Naik/turun', 'number:%'), 'rows' => $rows,
            'notes' => [self::VALUE_NOTE, 'Bila sebagian sudah dijual, pembelian paling lama dianggap terjual lebih dulu. Jumlahnya bisa berbeda dari daftar investasi yang memakai modal rata-rata.']];
    }

    private function daftarUtang(): array
    {
        return $this->debtList('payable');
    }

    private function daftarPaylater(): array
    {
        $rows = [];
        $sum = [0, 0, 0, 0, 0];
        foreach ($this->home->accounts()->where('type', 'credit')->orderBy('name')->get() as $a) {
            $bill = app(CreditBills::class)->of($a, $this->to);
            if ($bill['items']->isEmpty() && ! $bill['loose_interest']) {
                continue;
            }
            $rows[] = self::row(['', $a->name], 'head', 0, route('credit.show', $a->id));
            foreach ($bill['items'] as $i) {
                $v = [$i->amount, $i->principal, $i->interest, round($i->principal + $i->interest, 2), $i->left];
                $sum = self::plus($sum, $v);
                $rows[] = self::row([$i->date ?? '', $i->name, ...$v, $i->left <= 0 ? 'Lunas' : 'Belum lunas'], '', 1);
            }
            if ($v = $bill['loose_interest']) {
                $sum = self::plus($sum, [0, 0, $v, $v, 0]);
                $rows[] = self::row(['', 'Bunga pembayaran seluruh tagihan', null, null, $v, $v, null, ''], '', 1);
            }
        }
        $rows[] = self::row(['', 'Jumlah', ...array_map(fn ($x) => round($x, 2), $sum), ''], 'grand');

        return ['columns' => self::columns('date:Tanggal', 'text:Belanja', 'money:Harga belanja', 'money:Belanja dilunasi', 'money:Bunga', 'money:Total dibayar', 'money:Sisa tagihan', 'text:Status'), 'rows' => $rows,
            'notes' => ['Bunga adalah uang yang dibayar dikurangi harga belanja, dan masuk laba rugi pada tanggal pembayaran. Pembayaran tanpa pilihan belanja melunasi tagihan paling lama lebih dulu.']];
    }

    private function daftarPiutang(): array
    {
        return $this->debtList('receivable');
    }

    private function debtList(string $direction): array
    {
        $payable = $direction === 'payable';
        $rows = [];
        $sum = [0, 0, 0, 0];
        foreach (Debt::where('household_id', $this->home->id)->where('direction', $direction)->whereDate('start_date', '<=', $this->to)->with('payments')->orderBy('start_date')->get() as $d) {
            $paid = $d->payments->filter(fn ($p) => $p->date->toDateString() <= $this->to);
            $v = [(float) $d->initial_balance, round((float) $paid->sum('principal'), 2), round((float) $paid->sum('interest'), 2)];
            $v[] = round($v[0] - $v[1], 2);
            $sum = self::plus($sum, $v);
            $rows[] = self::row([$d->name, $d->counterparty ?? '', Labels::DEBT[$d->type], $d->start_date->toDateString(), $d->apr, (float) $d->minimum_payment, ...$v], '', 0, route('debts.show', $d->id));
        }
        if ($payable) {
            $balances = $this->journal->balances(null, $this->to);
            $own = array_keys(array_filter($this->coa->accounts, fn ($a) => isset($a->ledger) && $a->type === 'liability'));
            foreach ([...$this->coa->family('2-1000'), ...$own] as $code) {
                if ($v = -($balances[$code] ?? 0) / 100) {
                    $sum[3] += $v;
                    $rows[] = self::row([$this->coa->accounts[$code]->name, '', in_array($code, $own) ? 'Akun lain' : 'Rekening kartu kredit / paylater', '', null, null, null, null, null, $v], '', 0, $this->ledgerUrl($code));
                }
            }
        }
        $rows[] = self::row(['Jumlah', '', '', '', null, null, ...$sum], 'grand');

        return ['columns' => self::columns('text:Nama', 'text:'.($payable ? 'Pemberi pinjaman' : 'Peminjam'), 'text:Jenis', 'date:Mulai', 'number:Bunga % per tahun', 'money:Cicilan per bulan', 'money:Pokok awal', 'money:Pokok dibayar', 'money:Bunga dibayar', 'money:Sisa'), 'rows' => $rows];
    }

    private function realisasiAnggaran(): array
    {
        $budgets = $this->home->budgets()->whereBetween('period', [$this->from, $this->to])->groupBy('category_id')->selectRaw('category_id, SUM(amount) AS total')->pluck('total', 'category_id');
        $planned = [];
        foreach ($budgets as $id => $total) {
            $planned[$this->coa->byCategory[$id]] = (float) $total;
        }
        $actual = $this->journal->balances($this->from, $this->to);
        $rows = [];
        $sum = [0, 0, 0];
        foreach ($this->coa->accounts as $code => $a) {
            if ($a->type !== 'expense' || $a->parent || $a->section !== 'Beban') {
                continue;
            }
            $spent = array_sum(array_map(fn ($c) => $actual[$c] ?? 0, $this->coa->family($code))) / 100;
            $plan = $planned[$code] ?? 0;
            if (! $spent && ! $plan) {
                continue;
            }
            $v = [$plan, $spent, $plan - $spent];
            $sum = self::plus($sum, $v);
            $rows[] = self::row([$code, $a->name, ...$v, $plan ? round($spent / $plan * 100, 1) : null], '', 0, $this->ledgerUrl($code));
        }
        $rows[] = self::row(['', 'Jumlah', ...$sum, $sum[0] ? round($sum[1] / $sum[0] * 100, 1) : null], 'grand');

        return ['columns' => self::columns('code:Kode', 'text:Kategori', 'money:Anggaran', 'money:Realisasi', 'money:Selisih', 'number:Terpakai %'), 'rows' => $rows,
            'notes' => ['Selisih minus berarti pengeluaran melebihi anggaran, termasuk kategori yang tidak dianggarkan.']];
    }

    private function perAnggota(): array
    {
        $people = $this->home->beneficiaries()->orderBy('id')->pluck('name', 'id')->all() + [0 => 'Belum ditentukan'];
        $cells = [];
        foreach ($this->journal->entries as $e) {
            if ($e->activity !== 'operating' || $e->date < $this->from || $e->date > $this->to) {
                continue;
            }
            foreach ($e->lines as $code => $v) {
                $a = $this->coa->accounts[$code];
                if ($a->type === 'expense') {
                    $group = $a->parent ?? $code;
                    $cells[$group][$e->person ?? 0] = ($cells[$group][$e->person ?? 0] ?? 0) + $v;
                }
            }
        }
        ksort($cells);
        $people = array_filter($people, fn ($id) => (bool) array_filter($cells, fn ($c) => ! empty($c[$id])), ARRAY_FILTER_USE_KEY);
        $rows = [];
        $sum = array_fill(0, count($people) + 1, 0);
        foreach ($cells as $code => $by) {
            $v = array_map(fn ($id) => $by[$id] ?? 0, array_keys($people));
            $v[] = array_sum($v);
            $sum = self::plus($sum, $v);
            $rows[] = self::row([$code, $this->coa->accounts[$code]->name, ...array_map(fn ($x) => $x ? $x / 100 : null, $v)], '', 0, $this->ledgerUrl($code));
        }
        $rows[] = self::sum('Jumlah', $sum, 'grand');

        return ['columns' => self::columns('code:Kode', 'text:Kategori', ...array_map(fn ($n) => "money:$n", array_values($people)), ...['money:Jumlah']), 'rows' => $rows];
    }

    private function analisaKeuangan(): array
    {
        $c = new Consultant($this->home, $this->journal, $this->to);
        $score = $c->now->score;
        $rows = [self::row(['Skor kesehatan keuangan'], 'head'), self::row(['Skor', $score['value'] === null ? '-' : $score['value'].' dari 100', '', $score['name'] ?? Analysis::STATUS['none'], $c->summary()], '', 1), self::row(['Kelengkapan data', $c->complete['percent'].'%', '', '', $c->complete['missing'] ? 'Belum ada: '.mb_strtolower(implode(', ', array_column($c->missing(), 'name'))) : 'Semua data sudah terisi'], '', 1)];
        $rows[] = self::row(['Prioritas'], 'head');
        foreach ($c->advisor->items as $n => $i) {
            $rows[] = self::row([($n + 1).'. '.$i['title'], $i['money'], $i['when'], $i['difficulty'], trim($i['text'].' '.$i['reason'])], '', 1);
        }
        foreach ($c->config['groups'] as $key => $g) {
            $rows[] = self::row([$g['name']], 'head');
            foreach (array_filter($c->ratios, fn ($r) => $r['group'] === $key) as $r) {
                $rows[] = self::row([$r['name'], $r['text'], $r['target'], Analysis::STATUS[$r['status']], implode('. ', array_filter([$r['formula'], $r['meaning']]))], '', 1);
            }
        }
        $rows[] = self::row(['Imbal hasil periode ini'], 'head');
        foreach ((new Analysis($this->home, $this->from, $this->to, $this->journal))->ratios as $r) {
            $rows[] = self::row([$r->name, Analysis::text($r), $r->target, Analysis::STATUS[$r->status], $r->basis], '', 1);
        }

        return ['columns' => self::columns('text:Rasio', 'text:Hasil', 'text:Patokan', 'text:Keadaan', 'text:Penjelasan'), 'rows' => $rows, 'notes' => [$c->text['rule'], $c->text['note']]];
    }

    private function catatan(): array
    {
        $rows = [];
        foreach ([
            'Dasar penyusunan' => 'Laporan disusun untuk keuangan keluarga dengan meniru susunan laporan keuangan yang lazim di Indonesia. Laporan ini tidak diaudit dan bukan pernyataan kepatuhan terhadap standar akuntansi tertentu.',
            'Dasar pencatatan' => 'Setiap transaksi dijurnal berpasangan pada tanggal transaksinya. Pemasukan dan pengeluaran diakui saat uang diterima, dibayar, atau dibelanjakan dengan kartu kredit.',
            'Kas dan setara kas' => 'Terdiri dari uang tunai, rekening bank, e-wallet, dan tabungan. Deposito masuk kelompok investasi.',
            'Aset tetap' => 'Dicatat sebesar harga beli dikurangi akumulasi penyusutan. Penyusutan memakai garis lurus atau saldo menurun ganda sesuai pilihan pada tiap aset, dan dicatat setiap genap satu bulan sejak tanggal perolehan.',
            'Penilaian kembali' => 'Aset tanpa penyusutan, seperti tanah dan bangunan, bisa dinilai ulang. Selisihnya masuk surplus revaluasi, bukan laba rugi.',
            'Investasi' => 'Dicatat sebesar harga pasar terakhir. Emas memakai harga jual kembali, bukan harga toko. Selisih dari modal rata-rata masuk penghasilan komprehensif lain di ekuitas, sehingga naik turun harga tidak mengubah laba rugi. Saat investasi dijual, selisihnya dipindahkan ke laba rugi sebagai untung atau rugi penjualan. Dividen, kupon, dan bunga langsung menjadi pendapatan saat diterima.',
            'Utang dan piutang' => 'Dicatat sebesar sisa pokok. Bunga diakui saat dibayar atau diterima. KPR dan kredit kendaraan dikelompokkan sebagai liabilitas jangka panjang seluruhnya.',
            'Kartu kredit dan paylater' => 'Belanja diakui sebagai beban sebesar harga barang pada tanggal belanja. Bila yang dibayar lebih besar, selisihnya diakui sebagai beban bunga pada tanggal pembayaran.',
            'Modal awal' => 'Berisi saldo rekening, aset, investasi, dan utang yang sudah ada sebelum mulai mencatat, serta perolehan yang tidak dibayar dari rekening di aplikasi.',
        ] as $title => $text) {
            $rows[] = self::row([$title, $text], 'note');
        }

        return ['columns' => self::columns('text:Pokok', 'text:Penjelasan'), 'rows' => $rows];
    }
}
