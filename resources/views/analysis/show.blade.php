@extends('layouts.app')
@section('title', 'Analisa keuangan')
@php
    use App\Services\Accounting\Analysis;
    use App\Services\Consultant\Words;
    $score = $c->now->score;
    $items = $c->advisor->items;
    $top = $c->config['advice']['top'];
    $strong = $c->pick(true);
    $weak = $c->pick(false);
    $missing = $c->missing();
    $range = ['from' => today()->startOfMonth()->subMonths($months - 1)->format('Y-m'), 'to' => today()->format('Y-m')];
    $label = collect($history)->map(fn ($h) => \Illuminate\Support\Carbon::createFromFormat('!Y-m', $h['month'])->translatedFormat('M y'));
    $col = fn ($k) => array_column($history, $k);
    $symbol = config('finance.symbol');
    $net = $c->ratios['networth'];
    $moved = fn ($v) => $v === null ? 'belum ada data' : ($v < 0 ? 'turun ' : 'naik ').money(abs($v));
    $goals = $c->goals();
    $assume = $c->now->sum['retirement']['assumptions'] ?? null;
    $tone = ['good' => 'var(--lime)', 'watch' => '#fbbf24', 'bad' => '#fb7185', 'none' => 'var(--hero-soft)'][$score['tone']];
    $names = ['minimum' => ['Bayar minimum', 'Setiap utang dibayar sesuai cicilannya saja.'], 'snowball' => ['Snowball', 'Dahulukan sisa utang terkecil supaya cepat ada yang lunas.'], 'avalanche' => ['Avalanche', 'Dahulukan bunga tertinggi supaya total bunga paling hemat.']];
@endphp
@section('content')
<x-page title="Analisa keuangan"><a class="btn btn-quiet" href="{{ route('analysis.profile') }}"><x-icon name="sliders-horizontal" size="18" />Data analisa</a><a class="btn btn-quiet" href="{{ route('reports.print', ['slug' => 'analisa-keuangan'] + $range) }}"><x-icon name="printer" size="18" />Cetak PDF</a><a class="btn btn-quiet max-sm:hidden" href="{{ route('reports.excel', ['slug' => 'analisa-keuangan'] + $range) }}"><x-icon name="download" size="18" />Excel</a></x-page>

<section class="hero" aria-labelledby="score" x-data="story(@js($story))" data-url="{{ route('analysis.explain') }}" data-token="{{ csrf_token() }}">
    <div class="grid grid-cols-1 items-center gap-6 md:grid-cols-[15rem_minmax(0,1fr)]">
        <div class="mx-auto w-full max-w-60 text-center"><h2 id="score" class="sr-only">Skor kesehatan keuangan</h2>
            <x-gauge class="[--raised:rgb(255_255_255/0.14)]" :max="100" :parts="[[$score['value'] ?? 0, $tone, 'Skor '.($score['value'] ?? 0)]]" :label="$score['value'] === null ? 'Skor belum bisa dihitung' : 'Skor '.$score['value'].' dari 100, '.$score['name']"><span class="num text-5xl font-bold" style="font-family:var(--font-display)">{{ $score['value'] ?? '-' }}</span><span class="text-xs" style="color:var(--hero-soft)">dari 100</span></x-gauge>
            <p class="mt-2 font-display text-lg font-bold" style="color:{{ $tone }}">{{ $score['name'] ?? 'Belum bisa dinilai' }}</p></div>
        <div><p class="text-lg leading-relaxed" x-text="data ? data.kesimpulan : $el.textContent">{{ $c->summary() }}</p>
            <template x-if="data"><div class="mt-3 space-y-3" style="color:var(--hero-soft)"><p x-text="data.penyebab"></p><p x-text="data.penutup"></p><p class="text-xs">Kalimat ini disusun AI dari hasil hitungan aplikasi. Semua angkanya dihitung aplikasi.</p></div></template>
            @if ($ai)<button type="button" class="btn mt-4 border border-white/30 text-white hover:bg-white/10" x-show="! data" @click="ask" :disabled="busy"><span x-text="busy ? 'Menyusun penjelasan...' : 'Minta penjelasan AI'">Minta penjelasan AI</span></button><p class="mt-2 text-sm" role="status" x-text="error"></p>@endif
            <div class="mt-5"><p class="mb-1.5 flex justify-between text-sm" style="color:var(--hero-soft)"><span>Kelengkapan data</span><span class="num">{{ $c->complete['percent'] }}%</span></p><div class="h-1.5 overflow-hidden rounded-full bg-white/15"><i class="block h-full rounded-full" style="width:{{ $c->complete['percent'] }}%;background:var(--lime)"></i></div></div>
        </div>
    </div>
    <details class="mt-5 border-t border-white/15 pt-3 text-sm"><summary class="inline-flex min-h-9 items-center underline" style="color:var(--hero-soft)">Alasan di balik skor</summary>
        <table class="mt-2 w-full"><thead><tr class="text-left" style="color:var(--hero-soft)"><th class="py-1 font-normal">Kelompok</th><th class="py-1 text-right font-normal">Nilai</th><th class="py-1 text-right font-normal">Bobot</th></tr></thead><tbody>@foreach ($score['groups'] as $g)<tr><td class="py-1">{{ $g['name'] }}</td><td class="num py-1 text-right">{{ $g['value'] === null ? 'Belum ada data' : qty($g['value'], 0) }}</td><td class="num py-1 text-right">{{ qty($g['share'], 1) }}%</td></tr>@endforeach</tbody></table>
        <p class="mt-2" style="color:var(--hero-soft)">Sehat bernilai 100, waspada 50, bahaya 0, lalu dirata-rata per kelompok. Kelompok tanpa data dikeluarkan dan bobotnya dibagi ke kelompok lain.</p></details>
</section>

@if ($missing)
<details class="card mt-4"><summary class="flex min-h-8 items-center justify-between gap-3 font-semibold"><span>{{ count($missing) }} data belum lengkap</span><x-icon name="chevron-right" size="18" class="chev text-soft" /></summary>
    <ul class="mt-2 divide-y divide-line">@foreach ($missing as $m)<li class="py-2.5"><span class="block font-semibold">{{ $m['name'] }}</span><span class="block text-sm text-soft">{{ $m['why'] }}</span></li>@endforeach</ul>
    <a class="btn btn-primary mt-3" href="{{ route('analysis.profile') }}">Lengkapi data</a></details>
@endif

<section class="mt-7" aria-labelledby="prioritas"><h2 id="prioritas" class="mb-3 scroll-mt-20 text-xl font-bold">Prioritas bulan ini</h2>
    <ol class="grid grid-cols-1 gap-4 lg:grid-cols-3">@foreach (array_slice($items, 0, $top) as $n => $i)<x-priority :item="$i" :n="$n + 1" :story="$story['langkah'][$n + 1] ?? null" />@endforeach</ol>
    @if (count($items) > $top)<details class="mt-4"><summary class="btn btn-quiet w-full sm:w-auto">Lihat semua {{ count($items) }} langkah</summary><ol class="mt-4 grid grid-cols-1 gap-4 lg:grid-cols-3">@foreach (array_slice($items, $top, null, true) as $n => $i)<x-priority :item="$i" :n="$n + 1" />@endforeach</ol></details>@endif
    @if ($c->advisor->available > 0)<p class="hint">Uang yang bisa dibagikan {{ money($c->advisor->available) }} per bulan, dari sisa pemasukan{{ $c->advisor->cuts ? ' ditambah penghematan yang wajar' : '' }}. Total semua langkah tidak melebihi angka ini.</p>@endif
</section>

<div class="mt-7 grid grid-cols-1 gap-4 md:grid-cols-2">
    @foreach ([['Yang sudah kuat', $strong, 'Belum ada rasio yang mencapai batas sehat. Langkah prioritas di atas akan mengubahnya.'], ['Yang perlu dibenahi', $weak, 'Tidak ada masalah pada rasio yang bisa dihitung.']] as [$title, $rows, $empty])
        <section class="card"><h2 class="font-semibold">{{ $title }}</h2><ul class="divide-y divide-line">@forelse ($rows as $r)<li class="py-3"><span class="flex items-center justify-between gap-3"><span class="font-semibold">{{ $r['name'] }} <span class="num font-normal text-soft">{{ $r['text'] }}</span></span><x-status :value="$r['status']" /></span><span class="mt-1 block text-sm text-soft">{{ $r['meaning'] }}</span></li>@empty<li class="py-3 text-soft">{{ $empty }}</li>@endforelse</ul></section>
    @endforeach
</div>

<section class="mt-7" aria-labelledby="rasio"><h2 id="rasio" class="text-xl font-bold">Rasio keuangan</h2><p class="mt-1 mb-3 text-sm text-soft">{{ $c->now->f['months'] ? 'Rata-rata '.$c->now->f['months'].' bulan lengkap terakhir. THR dan bonus tidak dihitung sebagai pemasukan rutin.' : 'Rasio arus kas muncul setelah ada satu bulan lengkap.' }} {{ $c->text['rule'] }}</p>
    <div class="flex flex-col gap-4">
    @foreach ($score['groups'] as $key => $g)
        <section class="card py-3!"><h3 class="flex items-center justify-between gap-3 py-1.5 font-semibold"><span>{{ $g['name'] }}</span><span class="num text-sm font-normal text-soft">{{ $g['value'] === null ? 'Belum dinilai' : 'Nilai '.qty($g['value'], 0) }}</span></h3>
            <div class="divide-y divide-line">@foreach (array_filter($c->ratios, fn ($r) => $r['group'] === $key) as $r)
                <details id="rasio-{{ $r['key'] }}"><summary class="flex min-h-14 items-center gap-3 py-2"><span class="min-w-0 flex-1"><span class="block font-semibold">{{ $r['name'] }}</span><span class="num block text-sm text-soft">{{ $r['text'] }}</span></span><x-status :value="$r['status']" /><x-icon name="chevron-right" size="18" class="chev shrink-0 text-soft" /></summary>
                    <div class="grid gap-3 pb-4 md:grid-cols-2 md:gap-x-8"><div><p>{{ $r['meaning'] }}</p>@if ($r['cause'])<p class="mt-2 text-sm text-soft">{{ $r['cause'] }}</p>@endif @if ($r['act'])<p class="mt-2 font-semibold">{{ $r['act'] }}</p>@endif</div>
                        <dl class="space-y-2 text-sm">@foreach (array_filter(['Batas sehat' => $r['target'], 'Rumus' => $r['formula'], 'Tren' => $r['trend']['text'] ?? null, 'Selisih' => $r['gapText']]) as $dt => $dd)<div><dt class="text-soft">{{ $dt }}</dt><dd class="num wrap-anywhere {{ $dt === 'Tren' ? ['good' => 'text-good', 'bad' => 'text-bad'][$r['trend']['tone']] ?? '' : '' }}">{{ $dd }}</dd></div>@endforeach</dl>
                        @if ($r['key'] === 'networth' && $r['value'] !== null)<p class="text-sm text-soft md:col-span-2">Dibanding sebulan lalu {{ $moved($r['extra']['month']) }}, dibanding setahun lalu {{ $moved($r['extra']['year']) }}.</p>@endif
                        @if ($r['key'] === 'freedom' && $r['value'] !== null)<div class="md:col-span-2"><x-bar :value="$r['value']" :max="100" /></div>@endif
                        @if ($r['key'] === 'retirement' && $assume)<p class="text-sm text-soft md:col-span-2">Asumsi per tahun: inflasi {{ qty($assume['inflation'], 2) }}%, imbal hasil sebelum pensiun {{ qty($assume['return_before'], 2) }}%, saat pensiun {{ qty($assume['return_after'], 2) }}%, lama pensiun {{ $assume['years'] }} tahun, kebutuhan {{ qty($assume['spending_share'], 1) }}% dari pengeluaran sekarang di luar cicilan. Ini perkiraan, bukan janji hasil. <a class="underline" href="{{ route('analysis.profile') }}#asumsi">Ubah asumsi</a></p>@endif
                    </div></details>
            @endforeach</div></section>
    @endforeach
    </div>
</section>

@if (count($history) > 1)
<section class="mt-7" aria-labelledby="tren"><h2 id="tren" class="mb-3 text-xl font-bold">Tren {{ count($history) }} bulan lengkap</h2>
    <div class="grid grid-cols-1 gap-4 lg:grid-cols-3">
        @foreach ([
            ['Arus kas', ['kind' => 'bar', 'slim' => true, 'symbol' => $symbol, 'labels' => $label, 'series' => [['label' => 'Pemasukan', 'color' => '--series-in', 'data' => $col('income')], ['label' => 'Pengeluaran dan cicilan', 'color' => '--series-out', 'data' => $col('expense')]]], [['--series-in', 'Pemasukan'], ['--series-out', 'Pengeluaran dan cicilan']]],
            ['Kekayaan bersih', ['kind' => 'line', 'thin' => false, 'symbol' => $symbol, 'labels' => $label, 'series' => [['label' => 'Kekayaan bersih', 'color' => '--series-out', 'data' => $col('networth')]]], []],
            ['Skor kesehatan', ['kind' => 'line', 'symbol' => '', 'labels' => $label, 'series' => [['label' => 'Skor', 'color' => '--series-in', 'data' => $col('score')]], 'range' => [0, 100]], []],
        ] as [$title, $chart, $legend])
            <section class="card min-w-0"><h3 class="font-semibold">{{ $title }}</h3><div class="mt-3 h-48"><canvas data-chart="{{ json_encode($chart) }}" role="img" aria-label="Grafik {{ mb_strtolower($title) }} per bulan"></canvas></div>@if ($legend)<p class="mt-2 flex flex-wrap gap-x-4 text-xs text-soft">@foreach ($legend as [$k, $l])<span class="flex items-center gap-1.5"><i class="size-2 rounded-full" style="background:var({{ $k }})"></i>{{ $l }}</span>@endforeach</p>@endif</section>
        @endforeach
    </div>
    <details class="mt-2"><summary class="inline-flex min-h-9 items-center text-sm text-soft underline">Lihat angka per bulan</summary><div class="card mt-2 overflow-x-auto"><table class="table"><thead><tr><th>Bulan</th><th class="r">Pemasukan</th><th class="r">Pengeluaran dan cicilan</th><th class="r">Kekayaan bersih</th><th class="r">Skor</th></tr></thead><tbody>@foreach (array_reverse($history, true) as $n => $h)<tr><td class="whitespace-nowrap">{{ $label[$n] }}</td><td class="r">{{ money($h['income']) }}</td><td class="r">{{ money($h['expense']) }}</td><td class="r">{{ money($h['networth']) }}</td><td class="r">{{ $h['score'] ?? '-' }}</td></tr>@endforeach</tbody></table></div></details>
</section>
@endif

<section class="mt-7" aria-labelledby="rencana" x-data="plan(@js($done))" data-url="{{ route('analysis.check') }}" data-token="{{ csrf_token() }}"><h2 id="rencana" class="mb-3 text-xl font-bold">Rencana aksi</h2>
    <div class="grid grid-cols-1 items-start gap-4 lg:grid-cols-3">@foreach ($plan as $p)
        <section class="card"><h3 class="flex items-center justify-between gap-3 font-semibold"><span>{{ $p['name'] }}</span><span class="num text-sm font-normal text-soft" x-text="count(@js(array_column($p['items'], 'key')))">{{ count(array_intersect($done, array_column($p['items'], 'key'))) }} dari {{ count($p['items']) }}</span></h3>
            <ul class="mt-1 divide-y divide-line">@foreach ($p['items'] as $i)<li><label class="flex min-h-12 cursor-pointer items-start gap-3 py-3"><input type="checkbox" class="mt-0.5 size-5 shrink-0 accent-accent" value="{{ $i['key'] }}" @checked(in_array($i['key'], $done)) @change="save($event)"><span class="min-w-0 wrap-anywhere" :class="done.includes('{{ $i['key'] }}') && 'text-soft line-through'">{{ $i['text'] }}</span></label></li>@endforeach</ul></section>
    @endforeach</div><p class="hint" role="status" x-text="error || 'Centang tersimpan otomatis dan terlihat oleh suami dan istri.'">Centang tersimpan otomatis dan terlihat oleh suami dan istri.</p>
</section>

@if ($c->now->sum['spend'] !== null)
<section class="mt-7" aria-labelledby="simulasi" x-data="whatIf()" data-url="{{ route('analysis.simulate') }}" data-token="{{ csrf_token() }}"><h2 id="simulasi" class="mb-3 text-xl font-bold">Bagaimana jika</h2>
    <div class="grid grid-cols-1 items-start gap-4 lg:grid-cols-2">
        <form class="card flex flex-col gap-4" @input="later" @change="later" @submit.prevent="count">
            <p class="text-soft">Isi salah satu saja atau gabungkan, lalu tekan Hitung.</p>
            <fieldset><legend class="label">Ubah pengeluaran per bulan</legend><div class="grid gap-2 sm:grid-cols-3"><select class="input" name="sign" aria-label="Arah perubahan"><option value="-1">Kurangi</option><option value="1">Tambah</option></select><select class="input" name="class" aria-label="Kelompok pengeluaran"><option value="lifestyle">Gaya hidup</option><option value="needs">Kebutuhan pokok</option></select><x-money-input name="spend" aria-label="Jumlah perubahan" /></div><p class="hint">Rata-rata sekarang: gaya hidup {{ money($c->now->f['spend']['lifestyle']) }}, kebutuhan pokok {{ money($c->now->f['spend']['needs']) }}.</p></fieldset>
            <fieldset><legend class="label">Tambah cicilan baru per bulan</legend><div class="grid gap-2 sm:grid-cols-3"><select class="input" name="kind" aria-label="Jenis cicilan"><option value="consumptive">Konsumtif</option><option value="mortgage">Rumah</option></select><x-money-input name="instalment" aria-label="Cicilan per bulan" /><div class="relative"><input class="input pr-16" type="number" name="tenor" min="1" max="360" value="12" inputmode="numeric" aria-label="Lama cicilan dalam bulan"><span class="pointer-events-none absolute inset-y-0 right-3.5 flex items-center text-sm text-soft">bulan</span></div></div></fieldset>
            <div><label class="label" for="wi-saving">Naikkan tabungan per bulan</label><x-money-input name="saving" id="wi-saving" /><p class="hint">Diambil dari pos gaya hidup dan dihitung terkumpul selama 12 bulan.</p></div>
            <button class="btn btn-primary">Hitung</button>
        </form>
        <div class="card scroll-mt-4" aria-live="polite" x-ref="hasil"><h3 class="font-semibold">Hasil simulasi</h3>
            <template x-if="! result"><p class="mt-2 text-soft" x-text="error || 'Isi jumlahnya dulu, lalu tekan Hitung.'"></p></template>
            <template x-if="result"><div><template x-if="result.surplus"><div class="mt-2"><p class="text-sm text-soft">Sisa uang per bulan</p><p class="num text-2xl font-bold" :class="{ good: 'text-good', bad: 'text-bad' }[result.surplus.tone]" x-text="result.surplus.to"></p><p class="text-sm text-soft" x-text="`Sebelumnya ${result.surplus.from}`"></p></div></template>
                <p class="mt-3 font-semibold" x-text="result.score.from === result.score.to ? `Skor tetap ${result.score.to ?? '-'}, ${result.score.name ?? ''}` : `Skor ${result.score.from ?? '-'} jadi ${result.score.to ?? '-'}, ${result.score.name ?? ''}`"></p><template x-for="n in result.notes" :key="n"><p class="mt-1 text-sm text-soft" x-text="n"></p></template>
                <ul class="mt-3 divide-y divide-line"><template x-for="r in result.rows" :key="r.name"><li class="flex items-center justify-between gap-3 py-2.5"><span x-text="r.name"></span><span class="num text-right font-semibold" :class="{ good: 'text-good', bad: 'text-bad' }[r.tone]" x-text="`${r.from} jadi ${r.to}`"></span></li></template></ul></div></template>
            <p class="hint">Bunga cicilan baru diperkirakan {{ $c->config['debt']['simulation_apr']['consumptive'] }}% per tahun untuk konsumtif dan {{ $c->config['debt']['simulation_apr']['mortgage'] }}% untuk rumah. Simulasi tidak mengubah catatan Anda.</p></div>
    </div>
</section>
@endif

@if ($payoff)
<section class="mt-7" aria-labelledby="utang"><h2 id="utang" class="text-xl font-bold">Strategi pelunasan utang</h2>
    <form class="mt-3 mb-4 flex max-w-md items-end gap-2" action="{{ route('analysis') }}#utang"><div class="flex-1"><label class="label" for="extra">Tambahan bayar per bulan</label><x-money-input name="extra" :value="$extra ?: null" /></div><button class="btn btn-quiet min-h-12">Hitung</button></form>
    <div class="grid grid-cols-1 gap-4 md:grid-cols-3">@foreach ($payoff as $k => $p)
        <section class="card"><h3 class="font-semibold">{{ $names[$k][0] }}</h3><p class="mt-1 text-sm text-soft">{{ $names[$k][1] }}</p><p class="num mt-4 text-xl font-bold">{{ $p['months'] === null ? 'Tidak lunas' : Words::duration($p['months']) }}</p><p class="text-sm text-soft">{{ $p['months'] === null ? 'Pembayarannya belum menutup bunga dalam 50 tahun.' : 'Total bunga '.money($p['interest']) }}</p>
            @if ($p['order'])<ol class="mt-3 flex flex-col gap-1 border-t border-line pt-3 text-sm">@foreach ($p['order'] as $n => $mo)<li class="flex justify-between gap-2"><span class="truncate">{{ $n }}</span><span class="whitespace-nowrap text-soft">bulan ke-{{ $mo }}</span></li>@endforeach</ol>@endif</section>
    @endforeach</div>
    <p class="hint">@if ($payoff['avalanche']['months'] !== null && $payoff['snowball']['months'] !== null)@php($diff = $payoff['snowball']['interest'] - $payoff['avalanche']['interest']){{ $diff >= 1 ? 'Avalanche lebih hemat bunga '.money($diff).'. Snowball cocok bila Anda butuh semangat dari utang yang cepat lunas.' : 'Untuk utang Anda, kedua strategi memberi hasil yang sama.' }} @endif Bunga kartu kredit dan paylater dari rekening memakai perkiraan {{ $c->config['debt']['credit_apr'] }}% per tahun.</p>
</section>
@endif

<section class="mt-7" aria-labelledby="tujuan"><h2 id="tujuan" class="text-xl font-bold">Progres tujuan keuangan</h2><p class="mb-3 text-soft">Target dan setorannya Anda isi sendiri di menu Target & dana darurat.</p>
    @if ($goals)<div class="grid grid-cols-1 gap-4 md:grid-cols-2">@foreach ($goals as $g)
        <a href="{{ route('goals.show', $g['id']) }}" class="card hover:border-accent"><span class="flex justify-between gap-3 font-semibold"><span class="min-w-0 wrap-anywhere">{{ $g['name'] }}</span><span class="num">{{ qty($g['percent'], 1) }}%</span></span><span class="mt-2.5 block"><x-bar :value="$g['saved']" :max="$g['target']" /></span><span class="num mt-2 block text-sm text-soft">{{ money($g['saved']) }} dari {{ money($g['target']) }}</span>
            <span class="mt-2 block text-sm">{{ $g['lack'] <= 0 ? 'Target sudah tercapai.' : ($g['need'] === null ? 'Isi tenggat supaya setoran bulanannya bisa dihitung.' : ($g['late'] ? 'Tenggat sudah tiba, masih kurang '.money($g['lack']).'.' : 'Perlu setoran '.money($g['need']).' per bulan selama '.Words::duration($g['months']).'.')) }}</span></a>
    @endforeach</div>@else<x-empty icon="target" title="Belum ada tujuan">Tambahkan tujuan seperti dana pendidikan atau liburan untuk melihat setoran bulanannya.</x-empty>@endif
</section>

<section class="mt-7" aria-labelledby="hasil"><h2 id="hasil" class="mb-3 text-xl font-bold">Imbal hasil</h2>
    <nav aria-label="Periode imbal hasil" class="mb-3 flex flex-wrap gap-2">@foreach ([3, 6, 12, 24] as $n)<a class="pick {{ $n === $months ? 'pick-on' : '' }}" @if ($n === $months) aria-current="page" @endif href="{{ route('analysis', ['bulan' => $n]) }}#hasil">{{ $n }} bulan</a>@endforeach</nav>
    <dl class="grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-4">@foreach ($returns->ratios as $r)<div class="card flex flex-col"><dt class="font-display text-sm font-semibold">{{ $r->name }}</dt><dd class="mt-2 flex flex-1 flex-col items-start"><span class="num text-2xl font-bold">{{ Analysis::text($r) }}</span><span class="mt-1.5 mb-3 text-sm text-soft">{{ $r->basis }}</span><x-status class="mt-auto" :value="$r->status" /></dd></div>@endforeach</dl>
</section>
<p class="hint mt-7">{{ $c->text['note'] }}</p>
@endsection
