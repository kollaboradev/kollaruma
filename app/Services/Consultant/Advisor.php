<?php

namespace App\Services\Consultant;

/**
 * Prioritas, rencana aksi, dan kesimpulan konsultan berbasis aturan.
 * Uang yang dibagikan hanya surplus ditambah penghematan yang wajar, jadi total nominalnya tidak pernah melebihi kemampuan.
 */
class Advisor
{
    /** @var array<int, array> */
    public array $items = [];

    /** @var array<int, array{name:string, code:string, from:float, to:float, save:float}> */
    public array $cuts = [];

    /** Uang per bulan yang bisa dibagikan: surplus + penghematan. */
    public float $available = 0;

    public bool $critical;

    private array $c;

    /** Bulan saat langkah berikutnya bisa mulai, sisa uang bulan ini, dan uang rutin per bulan. */
    private int $at = 0;

    private float $left = 0;

    private float $base = 0;

    private bool $said = false;

    public function __construct(private Ratios $r, private array $text, private string $today)
    {
        $this->c = $r->config['advice'];
        $s = $r->sum;
        $this->critical = ($r->score['tone'] === 'bad') || ($s['surplus'] !== null && $s['surplus'] < 0 && $r->items['instalment']['status'] === 'bad');
        if ($s['spend'] === null || $s['income'] === null) {
            $this->unknown();
        } else {
            $this->findCuts();
            $this->steps();
        }
        usort($this->items, fn ($a, $b) => $a['step'] <=> $b['step']);
    }

    private function down(float $v): float
    {
        return floor(round($v / $this->c['round'], 6)) * $this->c['round'];
    }

    private function high(array $d): bool
    {
        $x = $this->r->config['debt'];

        return $d['balance'] > 0 && (in_array($d['type'], $x['high_types']) || $d['apr'] >= $x['high_apr']);
    }

    /** @return array[] utang berbunga tinggi (atau rendah), bunga tertinggi lebih dulu */
    private function debts(bool $high): array
    {
        $rows = array_values(array_filter($this->r->f['debts'], fn ($d) => $d['balance'] > 0 && $this->high($d) === $high));
        usort($rows, fn ($a, $b) => [Payoff::rate($b), $a['balance']] <=> [Payoff::rate($a), $b['balance']]);

        return $rows;
    }

    /** Pilih penghematan secukupnya, dari pos gaya hidup terbesar. Pos pokok hanya disentuh bila masih defisit. */
    private function findCuts(): void
    {
        $s = $this->r->sum;
        $deficit = max(0, -$s['surplus']);
        // Kebutuhan mendesak yang tidak tertutup sisa uang satu bulan membuat semua penghematan wajar dipakai.
        $urgent = $deficit > 0 || array_sum(array_column($this->debts(true), 'balance')) + max(0, $s['outgo'] - $s['liquid']) > $s['surplus'];
        $behind = $s['liquid'] < $s['target'] * $s['outgo'] || ($s['retirement']['gap'] ?? 0) > 0;
        $want = $urgent ? INF : ($behind ? max(0, $s['income'] * $this->r->config['ratios']['saving']['good'] / 100 - $s['surplus']) : 0);
        $take = function (array $classes, float $want) {
            $rows = array_values(array_filter($this->r->f['categories'], fn ($c) => in_array($c['class'], $classes)));
            usort($rows, fn ($a, $b) => [$b['amount'], $a['code']] <=> [$a['amount'], $b['code']]);
            foreach ($rows as $c) {
                $save = $this->down(min($c['amount'] * $this->c['cut'][$c['class']] / 100, $want === INF ? INF : ceil(max(0, $want) / $this->c['round']) * $this->c['round']));
                if ($save >= $this->c['cut_minimum']) {
                    $this->cuts[] = ['name' => $c['name'], 'code' => $c['code'], 'class' => $c['class'], 'from' => $c['amount'], 'to' => $c['amount'] - $save, 'save' => $save];
                    $want -= $save;
                }
            }
        };
        $take(['lifestyle', 'other'], $want);
        $short = $deficit - $this->saved();
        if ($short > 0) {
            $take(['needs'], $short);
        }
        $this->available = max(0, $s['surplus']) + $this->saved();
        $this->left = $this->base = $this->down(max(0, $s['surplus'] + $this->saved()));
    }

    private function saved(): float
    {
        return array_sum(array_column($this->cuts, 'save'));
    }

    private function cutText(): string
    {
        if (! $this->cuts) {
            return '';
        }
        $say = fn ($c) => $c['name'].' dari '.money($c['from']).' menjadi '.money($c['to']);
        $more = count($this->cuts) - 2;

        return 'Turunkan '.implode(' dan ', array_map($say, array_slice($this->cuts, 0, 2))).' per bulan'.($more > 0 ? ', ditambah '.$more.' pos kecil lain,' : '').' sehingga hemat '.money($this->saved()).'.';
    }

    /** Asal uang, disebut sekali di langkah pertama yang memakainya. */
    private function source(float $amount): string
    {
        if ($this->said || $amount <= 0) {
            return '';
        }
        $this->said = true;

        return $this->cuts && $this->r->sum['surplus'] >= 0 ? $this->cutText().' ' : '';
    }

    /**
     * Bagi uang untuk satu kebutuhan. Bila bulan ini sudah habis terpakai, langkahnya dijadwalkan setelah langkah sebelumnya.
     *
     * @return array{amount:float, monthly:float, start:int, months:?int}
     */
    private function allot(float $need, float $share = 100, ?float $cap = null): array
    {
        $now = $this->at === 0 && $this->left > 0;
        $give = $this->down(min(($now ? $this->left : $this->base) * $share / 100, $cap ?? INF));
        $give = min($give, ceil($need / $this->c['round']) * $this->c['round']);
        $months = $give > 0 ? (int) ceil(round($need / $give, 6)) : null;
        if ($now) {
            $this->left -= $give;
        }

        return ['amount' => $now ? $give : 0.0, 'monthly' => $give, 'start' => $now ? 0 : $this->at, 'months' => $months];
    }

    private function when(array $a): string
    {
        return $a['monthly'] <= 0 ? 'Dimulai setelah ada sisa uang bulanan' : ($a['start'] > 0 ? 'Mulai sekitar '.Words::date($this->today, $a['start']).', ' : '').($a['months'] !== null && $a['months'] <= 480 ? ($a['start'] > 0 ? 'selesai' : 'Selesai').' sekitar '.Words::date($this->today, $a['start'] + $a['months']) : ($a['start'] > 0 ? 'berjalan' : 'Berjalan').' terus setiap bulan');
    }

    /** Perkiraan rasio sebelum dan sesudah langkah ini selesai, dihitung ulang dengan mesin yang sama. */
    private function impact(callable $change, array $keys): array
    {
        $f = $change($this->r->f);
        $new = new Ratios($f, $this->r->config);
        $rows = [];
        foreach ($keys as $k) {
            [$a, $b] = [$this->r->items[$k], $new->items[$k]];
            if ($a['value'] !== null && $b['value'] !== null && abs($a['value'] - $b['value']) >= 0.05) {
                $rows[] = ['name' => $this->text['ratios'][$k]['name'], 'from' => Words::value($a['value'], $a['unit']), 'to' => Words::value($b['value'], $b['unit'])];
            }
        }
        if ($this->r->score['value'] !== null && $new->score['value'] !== null && $new->score['value'] !== $this->r->score['value']) {
            $rows[] = ['name' => 'Skor', 'from' => (string) $this->r->score['value'], 'to' => (string) $new->score['value']];
        }

        return $rows;
    }

    private function add(int $step, string $key, string $icon, string $title, string $text, string $reason, array $a, string $when, array $o = []): void
    {
        // Kesulitan diukur dari bagian sisa uang bulanan yang terpakai. Lebih dari seluruhnya berarti harus berhemat.
        $size = max($a['amount'] ?? 0, $a['monthly'] ?? 0) / max(1, $this->r->sum['surplus'] ?? 1) * 100;
        $d = $this->c['difficulty'];
        $level = $o['level'] ?? (($a['monthly'] ?? 0) <= 0 ? 'medium' : null) ?? ($size <= $d['easy'] ? 'easy' : ($size <= $d['medium'] ? 'medium' : 'hard'));
        $this->items[] = ['step' => $step, 'key' => $key, 'icon' => $icon, 'label' => $this->text['steps'][$step], 'title' => $title, 'text' => trim($text), 'reason' => $reason, 'amount' => $a['amount'] ?? 0.0, 'monthly' => $a['monthly'] ?? 0.0,
            'start' => $a['start'] ?? 0, 'months' => $a['months'] ?? null, 'money' => $o['money'] ?? $this->nominal($a), 'when' => $when, 'impact' => $o['impact'] ?? [], 'effect' => $o['effect'] ?? null, 'difficulty' => $this->text['difficulty'][$level], 'tip' => $o['tip'] ?? null, 'go' => $o['go'] ?? 'budgets'];
    }

    private function nominal(array $a): string
    {
        return ($a['amount'] ?? 0) > 0 ? money($a['amount']).(($a['months'] ?? 0) === 1 ? ' bulan ini' : ' per bulan') : (($a['monthly'] ?? 0) > 0 ? money($a['monthly']).' per bulan, belum mulai' : 'Belum ada dana');
    }

    private function unknown(): void
    {
        $s = $this->r->sum;
        if ($s['spend'] !== null) {
            $run = $s['outgo'] > 0 ? ' Dengan pengeluaran '.money($s['outgo']).' per bulan, saldo sekarang cukup untuk sekitar '.qty($s['liquid'] / $s['outgo'], 1).' bulan.' : '';
            $this->add(1, 'income', 'circle-alert', 'Pastikan ada pemasukan rutin', 'Catat gaji atau hasil usaha bulan ini. Bila pemasukan memang sedang berhenti, tahan semua pengeluaran yang bisa ditunda.'.$run, 'Tidak ada pemasukan rutin tercatat dalam 3 bulan terakhir, sedangkan pengeluaran tetap berjalan.', [], 'Minggu ini', ['money' => 'Tanpa biaya', 'go' => 'transactions', 'effect' => 'Rasio arus kas dan cicilan bisa dihitung', 'level' => 'medium']);
        } else {
            $this->add(1, 'record', 'receipt', 'Catat pemasukan dan pengeluaran satu bulan penuh', 'Mulai dari gaji, belanja dapur, tagihan, dan cicilan. Saran dengan nominal muncul setelah ada satu bulan lengkap.', 'Belum ada satu bulan lengkap yang tercatat.', [], 'Mulai hari ini', ['money' => 'Tanpa biaya', 'go' => 'transactions', 'effect' => 'Membuka semua rasio arus kas', 'level' => 'easy']);
        }
        $this->lateDebts();
        $this->health(null);
    }

    private function steps(): void
    {
        $f = $this->r->f;
        $s = $this->r->sum;
        $p = $f['profile'];

        // 1. Defisit arus kas.
        $deficit = max(0, -$s['surplus']);
        if ($deficit > 0) {
            $give = min($deficit, $this->saved());
            $short = $deficit - $give;
            $text = $this->cutText().($short > 0 ? ' Penghematan yang wajar baru menutup '.money($give).'. Sisanya '.money($short).' perlu dari pemasukan tambahan atau keringanan cicilan.' : '').' Berhenti memakai kartu kredit dan paylater untuk belanja baru.';
            $this->add(1, 'deficit', 'circle-alert', 'Tutup kekurangan '.money($deficit).' per bulan', $text, 'Pengeluaran '.money($s['outgo']).' lebih besar daripada pemasukan '.money($s['income']).'.', ['amount' => $give, 'monthly' => $give], 'Paling lambat '.Words::date($this->today, 1), [
                'impact' => $this->impact(fn ($f) => Scenario::spend($f, array_column($this->cuts, 'save', 'code')), ['spending', 'saving', 'lifestyle']), 'level' => $short > 0 ? 'hard' : null,
                'tip' => $short > 0 ? 'Hubungi kreditur sebelum menunggak untuk meminta perpanjangan tenor, dan bicarakan rencana ini dengan perencana keuangan bersertifikat.' : null,
            ]);
        }

        // 2. Cicilan menunggak atau hampir jatuh tempo.
        $this->lateDebts();

        // Iuran kesehatan dasar kecil dan melindungi semua langkah lain, jadi disisihkan lebih dulu walau urutannya keempat.
        $this->health($s['income']);

        // 3. Dana darurat awal satu bulan.
        $need = $s['outgo'] - $s['liquid'];
        $started = false;
        if ($need > 0) {
            $a = $this->allot($need);
            $started = $a['monthly'] > 0;
            $this->add(3, 'starter', 'shield', 'Kumpulkan dana darurat awal '.money($s['outgo']), $this->source($a['monthly']).($a['monthly'] > 0 ? 'Simpan '.money($a['monthly']).' per bulan di rekening terpisah sampai terkumpul satu bulan pengeluaran.' : 'Simpan setiap uang tambahan, termasuk THR atau bonus, sampai terkumpul satu bulan pengeluaran.'),
                'Saldo siap pakai baru '.money($s['liquid']).', cukup untuk '.qty($s['liquid'] / $s['outgo'], 1).' bulan.', $a, $this->when($a), ['impact' => $this->impact(fn ($f) => Scenario::liquid($f, $need), ['reserve', 'current']), 'go' => 'goals']);
            $this->after($a);
        }

        // 4. Asuransi jiwa bila ada tanggungan.
        if (($p['dependants'] ?? 0) > 0) {
            $this->life($s);
        }

        // 5. Utang berbunga tinggi.
        if ($high = $this->debts(true)) {
            $a = $this->allot(array_sum(array_column($high, 'balance')));
            $sim = Payoff::simulate($high, 'avalanche', $a['monthly']);
            $a['months'] = $sim['months'];
            $min = Payoff::simulate($high, 'minimum');
            $first = $high[0];
            $cheaper = $a['monthly'] > 0 && $sim['months'] !== null && $min['months'] !== null ? $min['interest'] - $sim['interest'] : 0;
            $total = array_sum(array_column($high, 'balance'));
            $spare = $s['liquid'] - $total;
            $this->add(5, 'high-debt', 'credit-card', 'Lunasi '.$first['name'].(count($high) > 1 ? ' dan '.(count($high) - 1).' utang berbunga tinggi lain' : ''), $this->source($a['monthly']).($a['monthly'] > 0 ? ($a['months'] === 1 && $a['amount'] > 0 ? 'Bayar '.money($a['monthly']).' dari sisa uang bulan ini, langsung selesai.' : 'Alihkan '.money($a['monthly']).' per bulan sebagai tambahan di luar cicilan wajib ke '.$first['name'].'.') : 'Bayar cicilan wajibnya tepat waktu dulu, lalu tambahkan begitu ada sisa uang.').' Jangan mengambil pinjaman baru untuk menutupnya.',
                'Bunganya '.qty($first['apr'], 2).'% per tahun'.(! empty($first['estimated']) ? ' (perkiraan)' : '').', beban termahal Anda saat ini. Sisa seluruhnya '.money($total).'.'.($cheaper >= 1 ? ' Tambahan ini menghemat bunga sekitar '.money($cheaper).'.' : ''),
                $a, $this->when($a), ['impact' => $this->impact(fn ($f) => Scenario::clear($f, array_column($high, 'key')), ['consumptive', 'instalment', 'leverage', 'current']), 'go' => 'debts',
                    'tip' => $spare >= $s['outgo'] && $a['months'] !== 1 ? 'Ingin lebih cepat? Saldo Anda cukup untuk melunasinya sekaligus dan masih tersisa '.qty($spare / $s['outgo'], 1).' bulan pengeluaran.' : ($this->critical ? 'Minta restrukturisasi atau penghapusan denda ke kreditur, terutama bila cicilan mulai terlewat.' : null)]);
            $this->after($a);
            // Cicilan yang lunas menambah uang bulanan, setelah menutup kekurangan yang belum tertutup penghematan.
            $this->base = $this->down(max(0, $this->base + array_sum(array_column($high, 'pay')) - max(0, $deficit - $this->saved())));
        }

        // 6 sampai 8 berjalan bersamaan dengan porsi masing-masing.
        $goals = array_values(array_filter($f['goals'], fn ($g) => $g['type'] !== 'emergency' && $g['target'] > $g['saved']));
        $ret = $s['retirement'];
        $need = $s['target'] * $s['outgo'] - ($started ? max($s['liquid'], $s['outgo']) : $s['liquid']);
        $phase = $this->at;
        $pot = $phase === 0 ? $this->left : $this->base;
        $invest = $ret === null || $ret['gap'] > 0;
        $save = 0;
        if ($need > 0) {
            $a = $this->allot($need, $goals || $invest ? $this->c['reserve_share'] : 100);
            $save = $a['monthly'];
            $this->add(6, 'reserve', 'shield', 'Penuhi dana darurat '.$s['target'].' bulan', $this->source($a['monthly']).($a['monthly'] > 0 ? 'Sisihkan '.money($a['monthly']).' per bulan sampai terkumpul '.money($s['target'] * $s['outgo']).'.' : 'Targetnya '.money($s['target'] * $s['outgo']).'. Mulai begitu ada sisa uang bulanan.'),
                'Sekarang '.money($s['liquid']).', masih kurang '.money($s['target'] * $s['outgo'] - $s['liquid']).'.', $a, $this->when($a), ['impact' => $this->impact(fn ($f) => Scenario::liquid($f, max(0, $s['target'] * $s['outgo'] - $s['liquid'])), ['reserve', 'current']), 'go' => 'goals']);
        }
        $this->grow($goals, $ret, $invest, $pot - $save, $phase, $need > 0);
    }

    private function after(array $a): void
    {
        // Selesai di bulan pertama dan masih ada sisa: langkah berikutnya ikut berjalan bulan ini.
        if (! ($a['amount'] > 0 && $a['months'] === 1 && $this->left > 0)) {
            $this->at += $a['months'] ?? 0;
            $this->left = 0;
        }
    }

    /** 7. Tujuan dan pensiun, lalu 8. utang berbunga rendah. */
    private function grow(array $goals, ?array $ret, bool $invest, float $pot, int $phase, bool $building): void
    {
        $now = $phase === 0;
        $part = fn (float $v, ?int $months = null) => ['amount' => $now ? $v : 0.0, 'monthly' => $v, 'start' => $phase, 'months' => $v > 0 ? $months : null];
        if ($goals) {
            usort($goals, fn ($a, $b) => [$a['months'] ?? 9999, $a['name']] <=> [$b['months'] ?? 9999, $b['name']]);
            $g = $goals[0];
            $lack = $g['target'] - $g['saved'];
            $want = $g['months'] !== null ? $lack / max(1, $g['months']) : $lack / 12;
            $v = $this->down(min(ceil($want / $this->c['round']) * $this->c['round'], $pot * ($invest ? $this->c['goal_share'] : 100) / 100));
            $a = $part($v, $v > 0 ? (int) ceil(round($lack / $v, 6)) : null);
            $late = $g['months'] !== null && ($a['months'] === null || max(1, $g['months']) < $a['start'] + $a['months']);
            $pot -= $v;
            $this->add(7, 'goal', 'target', 'Siapkan dana '.$g['name'], $this->source($v).($v > 0 ? 'Setor '.money($v).' per bulan sampai terkumpul '.money($g['target']).'.' : 'Tunda setoran sampai langkah sebelumnya selesai.').($late ? ' Supaya sesuai tenggat dibutuhkan '.money($want).' per bulan, jadi pertimbangkan mundur atau kecilkan targetnya.' : ''),
                'Sudah terkumpul '.money($g['saved']).' dari '.money($g['target']).'.', $a, $this->when($a), ['effect' => 'Mendekati target tanpa berutang', 'go' => 'goals']);
        }
        $low = $this->debts(false);
        if ($invest) {
            $v = $this->down($pot * ($low && ! $building ? $this->c['invest_share'] : 100) / 100);
            $v = $ret && $ret['monthly'] !== null ? min($v, ceil($ret['monthly'] / $this->c['round']) * $this->c['round']) : $v;
            $a = $part($v);
            $pot -= $v;
            $this->add(7, 'retirement', 'trending-up', 'Mulai rutin menyiapkan pensiun', $this->source($v).($v > 0 ? 'Sisihkan '.money($v).' per bulan untuk investasi jangka panjang yang sesuai dengan profil risiko Anda.' : 'Mulai setelah langkah sebelumnya selesai.').' Hasil investasi tidak pasti dan nilainya bisa turun.',
                $ret ? 'Dana pensiun diperkirakan baru '.qty(Ratios::part($ret['fund'], $ret['need']), 1).'% dari kebutuhan, dengan asumsi yang bisa Anda ubah di data analisa.' : 'Usia dan target pensiun belum diisi, jadi kebutuhan pastinya belum bisa dihitung.',
                $a, $this->when($a), ['impact' => $ret && $v > 0 ? $this->impact(fn ($f) => ['invest_new' => ($f['invest_new'] ?? 0) + $v] + $f, ['retirement']) : [], 'go' => 'investments', 'effect' => $ret ? null : 'Isi data analisa untuk melihat dampaknya']);
        }
        if ($low) {
            $v = $building ? 0.0 : $this->down($pot);
            $a = $part($v);
            $d = $low[0];
            $plan = $v > 0 ? Payoff::simulate($low, 'avalanche', $v) : null;
            $min = Payoff::simulate($low, 'minimum');
            $save = $plan && $plan['months'] !== null && $min['months'] !== null ? $min['interest'] - $plan['interest'] : 0;
            $a['months'] = $plan['months'] ?? null;
            $this->add(8, 'low-debt', 'hand-coins', 'Percepat pelunasan '.$d['name'], $this->source($v).($v > 0 ? 'Bayar tambahan pokok '.money($v).' per bulan. Tanyakan dulu biaya penalti pelunasan dipercepat.' : 'Cukup bayar sesuai jadwal dulu. Percepat setelah dana darurat penuh.'),
                'Bunganya '.qty($d['apr'], 2).'% per tahun, termasuk rendah, jadi tidak perlu didahulukan.'.($save >= 1 ? ' Tambahan ini menghemat bunga sekitar '.money($save).'.' : ''), $a, $v > 0 ? $this->when($a) : 'Setelah dana darurat penuh',
                ['go' => 'debts', 'impact' => $v > 0 ? $this->impact(fn ($f) => Scenario::pay($f, $d['key'], $v * 12), ['leverage']) : [], 'effect' => $v > 0 ? null : 'Belum mengubah rasio sekarang', 'money' => $v > 0 ? null : 'Sesuai cicilan biasa']);
        }
        if (! $this->items) {
            $this->add(7, 'keep', 'circle-check', 'Pertahankan kebiasaan sekarang', 'Tidak ada yang mendesak. Tinjau lagi analisa ini bulan depan dan naikkan tabungan setiap kali pemasukan bertambah.', 'Semua prioritas sudah terpenuhi.', [], 'Setiap bulan', ['money' => 'Tanpa biaya', 'effect' => 'Menjaga skor tetap sehat', 'go' => 'goals']);
        }
    }

    private function lateDebts(): void
    {
        foreach ($this->r->f['debts'] as $d) {
            $missed = $d['missed'] ?? 0;
            $late = ! empty($d['late']);
            $soon = isset($d['due_in']) && $d['due_in'] <= $this->r->config['debt']['due_soon_days'] && empty($d['paid']);
            if ($d['balance'] <= 0 || $d['pay'] <= 0 || (! $missed && ! $late && ! $soon)) {
                continue;
            }
            $extra = $d['pay'] * $missed;
            $give = min($this->left, $extra);
            $this->left -= $give;
            $total = $extra + ($late || $soon ? $d['pay'] : 0);
            $text = $missed || $late
                ? 'Bayar '.money($total).' ke '.$d['name'].'. Bila sudah dibayar, catat pembayarannya supaya analisa ini tepat.'.($extra > $give ? ' Bila belum sanggup penuh, minta keringanan ke kreditur sebelum denda bertambah.' : '')
                : 'Siapkan '.money($total).' untuk '.$d['name'].'. Pastikan saldonya sudah ada sehari sebelum jatuh tempo.';
            $this->add(2, 'due-'.$d['key'], 'calendar-clock', ($missed || $late ? 'Selesaikan cicilan ' : 'Siapkan cicilan ').$d['name'], $text, $missed ? $missed.' bulan sebelumnya belum tercatat dibayar.' : ($late ? 'Jatuh tempo bulan ini sudah lewat dan belum tercatat dibayar.' : 'Jatuh tempo '.($d['due_in'] === 0 ? 'hari ini.' : $d['due_in'].' hari lagi.')),
                ['amount' => $give], $missed || $late ? 'Dalam 7 hari' : ($d['due_in'] === 0 ? 'Hari ini' : 'Dalam '.$d['due_in'].' hari'), ['money' => $give > 0 ? money($give).' dari sisa bulan ini, total '.money($total) : money($total).($extra > 0 ? '' : ', sudah termasuk pengeluaran bulanan'), 'effect' => 'Menghindari denda dan catatan kredit yang buruk', 'go' => 'debts', 'level' => $extra > $give ? 'hard' : 'easy']);
        }
    }

    private function health(?float $income): void
    {
        $p = $this->r->f['profile'];
        if (($p['health'] ?? null) === null) {
            $this->add(4, 'health', 'heart-pulse', 'Periksa perlindungan kesehatan keluarga', 'Pastikan semua anggota keluarga terdaftar dan aktif di BPJS Kesehatan, lalu isi di data analisa.', 'Data perlindungan kesehatan belum diisi.', [], 'Paling lambat '.Words::date($this->today, 1), ['money' => 'Tanpa biaya', 'effect' => 'Mencegah biaya rawat inap menghabiskan tabungan', 'go' => 'analysis.profile', 'level' => 'easy']);
        } elseif ($p['health'] === 'none') {
            $people = 1 + ($p['dependants'] ?? 0) + (($p['marital'] ?? null) === 'married' ? 1 : 0);
            $cost = $this->c['health_premium'] * $people;
            $give = min($this->left, $cost);
            $this->left -= $give;
            $this->base = max(0, $this->base - $give);
            $this->add(4, 'health', 'heart-pulse', $people > 1 ? 'Daftarkan keluarga ke BPJS Kesehatan' : 'Daftar BPJS Kesehatan', 'Siapkan sekitar '.money($cost).' per bulan untuk '.$people.' orang di kelas III. Ini perkiraan, cek tarif terbaru saat mendaftar.', 'Belum ada perlindungan kesehatan yang aktif. Satu kali rawat inap bisa menghapus seluruh tabungan.', ['amount' => $give, 'monthly' => $give], 'Paling lambat '.Words::date($this->today, 1), ['money' => money($cost).' per bulan', 'effect' => 'Mencegah utang karena biaya berobat', 'go' => 'analysis.profile']);
        }
    }

    private function life(array $s): void
    {
        $i = $this->r->items['life'];
        $n = $this->r->f['profile']['dependants'];
        if ($i['status'] === 'none') {
            $this->add(4, 'life', 'users', 'Cek uang pertanggungan asuransi jiwa', 'Lihat polis pribadi dan dari kantor, lalu isi jumlahnya di data analisa. Kebutuhan Anda sekitar '.money($s['lifeNeed']).'.', 'Ada '.$n.' orang yang bergantung pada penghasilan Anda.', [], 'Paling lambat '.Words::date($this->today, 1), ['money' => 'Tanpa biaya', 'effect' => 'Rasio asuransi jiwa bisa dihitung', 'go' => 'analysis.profile', 'level' => 'easy']);
        } elseif ($i['gap'] > 0) {
            $cap = $this->down($s['income'] * $this->c['life_budget'] / 100);
            $a = $this->allot($cap, 100, $cap);
            $a['months'] = null;
            $this->base = max(0, $this->base - $a['monthly']);
            $this->add(4, 'life', 'users', 'Tambah perlindungan asuransi jiwa', $this->source($a['monthly']).'Tambah uang pertanggungan '.money($i['gap']).'. Bandingkan minimal tiga penawaran asuransi jiwa murni tanpa unsur investasi, dan batasi premi '.money($cap).' per bulan.', 'Ada '.$n.' orang yang bergantung pada penghasilan Anda. Pertanggungan sekarang '.money($i['a']).' dari kebutuhan '.money($i['b']).'.', $a, $a['amount'] > 0 ? 'Paling lambat '.Words::date($this->today, 2) : $this->when($a),
                ['impact' => $this->impact(function ($f) use ($s) {
                    $f['profile']['life_cover'] = $s['lifeNeed'];

                    return $f;
                }, ['life']), 'go' => 'analysis.profile']);
        }
    }

    /** Rencana 30 hari, 90 hari, dan 12 bulan. Kunci tiap butir tetap supaya centangnya tersimpan. */
    public function plan(array $missing): array
    {
        $s = $this->r->sum;
        $by = array_column($this->items, null, 'key');
        $p30 = $p90 = $p365 = [];
        foreach ($this->items as $i) {
            if ($i['amount'] > 0 || str_starts_with($i['key'], 'due-') || in_array($i['key'], ['income', 'record', 'health']) || ($i['key'] === 'life' && $i['monthly'] <= 0)) {
                $p30[$i['key']] = $i['title'].($i['amount'] > 0 && ! str_starts_with($i['key'], 'due-') ? ': '.money($i['amount']).' bulan ini' : '');
            }
        }
        foreach (array_slice($this->cuts, 0, 3) as $c) {
            $p30['cut-'.$c['code']] = 'Batasi '.$c['name'].' paling banyak '.money($c['to']).' bulan ini';
        }
        if ($missing) {
            $p30['data'] = 'Lengkapi '.count($missing).' data analisa yang belum diisi';
        }
        $grow = fn (string $k, int $n) => $by[$k]['monthly'] * max(0, $n - $by[$k]['start']);
        foreach (['starter' => 'Dana darurat awal', 'reserve' => 'Dana darurat'] as $k => $name) {
            if (isset($by[$k]) && $by[$k]['monthly'] > 0) {
                $goal = $k === 'starter' ? $s['outgo'] : $s['target'] * $s['outgo'];
                $from = $k === 'reserve' && ($by['starter']['monthly'] ?? 0) > 0 ? max($s['liquid'], $s['outgo']) : $s['liquid'];
                foreach ([3 => &$p90, 12 => &$p365] as $n => &$list) {
                    if ($by[$k]['start'] < $n) {
                        $list[$k] = $name.' mencapai '.money(min($goal, $from + $grow($k, $n)));
                    }
                }
                unset($list);
            }
        }
        if (isset($by['high-debt'])) {
            $m = $by['high-debt']['months'] === null ? null : $by['high-debt']['start'] + $by['high-debt']['months'];
            $p90['high-debt'] = 'Tidak ada tambahan utang konsumtif selama 3 bulan';
            if ($m !== null && $m <= 12) {
                $p365['high-debt'] = 'Semua utang berbunga tinggi lunas, sekitar '.Words::date($this->today, $m);
            } else {
                $p365['high-debt'] = 'Tinjau ulang cicilan utang berbunga tinggi dan minta keringanan bunga';
            }
        }
        if ($this->critical) {
            $p30['creditor'] = 'Hubungi kreditur untuk membahas keringanan cicilan';
            $p90['planner'] = 'Berkonsultasi dengan perencana keuangan bersertifikat';
        }
        if (isset($by['life']) && $by['life']['monthly'] > 0) {
            $p90['life'] = 'Bandingkan tiga penawaran asuransi jiwa murni';
        }
        if (isset($by['goal']) && $by['goal']['monthly'] > 0) {
            $p365['goal'] = ucfirst(mb_substr($by['goal']['title'], 8)).' bertambah '.money(min($grow('goal', 12), max(0, $by['goal']['monthly'] * ($by['goal']['months'] ?? 0))));
        }
        if (isset($by['retirement']) && $by['retirement']['monthly'] > 0 && $by['retirement']['start'] < 12) {
            $p365['retirement'] = 'Investasi pensiun bertambah '.money($grow('retirement', 12)).', belum termasuk naik turunnya nilai';
        }
        $p90['review'] = 'Tinjau skor dan bandingkan dengan sekarang'.($this->r->score['value'] !== null ? ' ('.$this->r->score['value'].')' : '');
        $p365['raise'] = 'Pakai THR dan bonus untuk prioritas pertama yang belum selesai, bukan pengeluaran baru';
        $p365['yearly'] = 'Perbarui uang pertanggungan, target pensiun, dan nilai aset';
        $rows = fn (string $prefix, array $list) => array_map(fn ($k, $t) => ['key' => $prefix.$k, 'text' => $t], array_keys($list), $list);

        return [['days' => 30, 'name' => '30 hari', 'items' => $rows('30:', $p30)], ['days' => 90, 'name' => '90 hari', 'items' => $rows('90:', $p90)], ['days' => 365, 'name' => '12 bulan', 'items' => $rows('365:', $p365)]];
    }

    /** Kesimpulan konsultan dalam dua atau tiga kalimat, dimulai dari hasilnya. */
    public function summary(array $strengths, array $problems): string
    {
        $t = $this->text['summary'];
        $s = $this->r->sum;
        $score = $this->r->score;
        $first = $score['value'] === null ? $t['none'] : Words::fill($t['open'], ['category' => $score['name'], 'score' => $score['value']]);
        if ($this->r->f['months'] > 0 && $this->r->f['months'] < $this->r->config['average_months']) {
            $first .= ' '.Words::fill($t['partial'], ['months' => $this->r->f['months']]);
        }
        $second = match (true) {
            $s['surplus'] !== null && $s['surplus'] < 0 => Words::fill($t['deficit'], ['amount' => money(-$s['surplus'])]),
            (bool) $problems => Words::fill($t['problem'], ['name' => mb_strtolower($problems[0]['name']), 'value' => $problems[0]['text'], 'target' => mb_strtolower($problems[0]['target'])]),
            $score['value'] !== null => $t['fine'],
            default => null,
        };
        $third = $this->critical ? $t['critical'] : ($this->items ? Words::fill($t['next'], ['title' => mb_strtolower(mb_substr($this->items[0]['title'], 0, 1)).mb_substr($this->items[0]['title'], 1)]) : null);

        return implode(' ', array_filter([$first, $second, $third]));
    }
}
