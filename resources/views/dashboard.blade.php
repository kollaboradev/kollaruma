@extends('layouts.app')
@section('title', 'Beranda')
@php
    use App\Services\Accounting\Analysis;
    use App\Support\Labels;
    $symbol = config('finance.symbol');
    $left = $flow->income - $flow->expense;
    $worth = ['kind' => 'line', 'hero' => true, 'tag' => money_short($now['net_worth']), 'symbol' => $symbol, 'labels' => $trend->map(fn ($s) => $s->period->translatedFormat('M y')), 'series' => [['label' => 'Kekayaan bersih', 'color' => '--lime', 'data' => $trend->pluck('net_worth')]]];
    $cash = ['kind' => 'line', 'tag' => money_short($flow->income), 'symbol' => $symbol, 'labels' => array_map(fn ($r) => $r->month->translatedFormat('M'), $months), 'series' => [
        ['label' => 'Pemasukan', 'color' => '--series-in', 'data' => array_column($months, 'income')], ['label' => 'Pengeluaran', 'color' => '--series-out', 'data' => array_column($months, 'expense')]]];
    $bars = ['kind' => 'bar', 'slim' => true, 'symbol' => $symbol, 'labels' => array_keys($daily), 'series' => [
        ['label' => 'Belanja', 'color' => array_map(fn ($d) => today()->setDay($d)->isWeekend() ? '--series-in' : '--series-out', array_keys($daily)), 'data' => array_values($daily)]]];
    $earned = array_sum(array_column($months, 'income'));
    $kept = $earned - array_sum(array_column($months, 'expense'));
    $prev = $trend->count() > 1 ? $trend[$trend->count() - 2]->net_worth : null;
    $diff = $prev === null ? null : $now['net_worth'] - $prev;
    $used = $flow->income > 0 ? $flow->expense / $flow->income * 100 : null;
    $groups = [['accounts', 'Rekening', 'accounts.index', 1], ['investments', 'Investasi', 'investments.index', 2], ['assets', 'Aset', 'assets.index', 3], ['receivables', 'Piutang', 'debts.index', 4]];
    $byId = $accounts->keyBy('id');
    $share = fn ($v, $of) => $of > 0 ? round($v / $of * 100).'%' : '';
    $spent = $categories->sum('total');
    $peak = max([...$daily, 0]);
@endphp
@section('content')
<header class="mb-5 flex flex-wrap items-end justify-between gap-4">
    <x-greeting />
    @if (may('transactions.create'))<div class="grid w-full grid-cols-4 gap-2 sm:w-auto" role="group" aria-label="Catat cepat">
        @foreach ([['expense', 'Belanja', 'shopping-bag'], ['income', 'Pemasukan', 'arrow-down-left'], ['transfer', 'Transfer', 'arrow-left-right']] as [$t, $l, $i])
            <button type="button" x-data @click="$dispatch('tx-type', '{{ $t }}'); $store.sheet.open = true" class="quick"><x-icon :name="$i" class="text-accent-ink" />{{ $l }}</button>
        @endforeach
        @allowed('investments.create')<a href="{{ route('investments.create') }}" class="quick"><x-icon name="trending-up" class="text-accent-ink" />Investasi</a>@endallowed
    </div>@endif
</header>
@if ($held->isNotEmpty())
    <a href="{{ route('recurring.index') }}" class="mb-4 flex items-start gap-3 rounded-card border border-bad bg-card p-4 hover:bg-raised"><x-icon name="circle-alert" class="text-bad" /><span><span class="block font-semibold">{{ $held->count() }} transaksi rutin tertunda karena saldo kurang</span><span class="block text-sm text-soft">{{ $held->pluck('description')->implode(', ') }}. Dicatat otomatis setelah saldo rekeningnya cukup.</span></span></a>
@endif
<div class="grid grid-cols-1 gap-4 lg:grid-cols-3">
    <section class="hero min-w-0 lg:col-span-2" aria-labelledby="nw">
        <h2 id="nw" class="font-sans text-base font-semibold" style="color:var(--hero-soft)">Kekayaan bersih</h2>
        <p class="num mt-1 font-display text-[clamp(2rem,9vw,2.75rem)] leading-tight font-bold tracking-tight wrap-anywhere sm:text-5xl">{{ money($now['net_worth']) }}</p>
        @if ($diff !== null)<p class="mt-2 flex items-center gap-1.5 text-sm" style="color:var(--hero-soft)"><x-icon class="text-(--lime)" :name="$diff >= 0 ? 'arrow-up-right' : 'arrow-down-left'" size="16" />{{ $diff >= 0 ? 'Naik' : 'Turun' }} {{ money(abs($diff)) }} dari bulan lalu</p>@endif
        @if ($sharedPrivate !== null)<p class="mt-1 text-sm" style="color:var(--hero-soft)">Ditambah saldo pribadi yang dibagikan totalnya: {{ money($sharedPrivate) }}</p>@endif
        <div class="mt-5 h-44 sm:h-52"><canvas data-chart="{{ json_encode($worth) }}" role="img" aria-label="Grafik kekayaan bersih per bulan"></canvas></div>
        <details class="mt-3 text-sm" style="color:var(--hero-soft)"><summary class="inline-flex min-h-8 items-center underline">Lihat angka per bulan</summary>
            <table class="mt-2 w-full"><tbody>@foreach ($trend->reverse() as $s)<tr><td class="py-1">{{ $s->period->translatedFormat('F Y') }}</td><td class="text-right tabular-nums">{{ money($s->net_worth) }}</td></tr>@endforeach</tbody></table>
        </details>
    </section>

    <section class="card flex min-w-0 flex-col" aria-labelledby="flow">
        <h2 id="flow" class="font-semibold">{{ $flow->month->translatedFormat('F Y') }}</h2>
        <x-gauge class="mx-auto my-5 w-full max-w-52" :max="100" :parts="[[min(100, $used ?? 0), 'var('.(($used ?? 0) > 100 ? '--bad' : '--series-out').')', round($used ?? 0).'% pemasukan terpakai']]" :label="$used === null ? 'Belum ada pemasukan bulan ini' : round($used).'% pemasukan bulan ini sudah terpakai'">
            @if ($used === null)<span class="px-10 text-sm">Belum ada pemasukan</span>@else<span class="num text-3xl font-bold">{{ round($used) }}%</span><span class="text-xs text-soft">terpakai</span>@endif</x-gauge>
        <dl class="mt-auto flex flex-col gap-3">
            @foreach ([['Pemasukan', $flow->income], ['Pengeluaran', $flow->expense]] as [$l, $v])<div><dt class="text-sm text-soft">{{ $l }}</dt><dd class="num text-lg font-semibold wrap-anywhere">{{ money($v) }}</dd></div>@endforeach
            <div class="border-t border-line pt-3"><dt class="text-sm text-soft">{{ $left >= 0 ? 'Sisa' : 'Kurang' }}</dt><dd class="num text-2xl font-bold wrap-anywhere {{ $left >= 0 ? 'text-good' : 'text-bad' }}">{{ money(abs($left)) }}</dd></div>
        </dl>
    </section>

    <section class="lg:col-span-3" aria-label="Susunan kekayaan">
        <dl class="grid grid-cols-2 gap-px overflow-hidden rounded-card border border-line bg-line lg:grid-cols-5">
            @foreach ([['Total kekayaan', $position->asset, route('reports.show', 'posisi-keuangan')], ['Saldo rekening', $now['accounts'], route('accounts.index')], ['Investasi', $now['investments'], route('investments.index')], ['Aset', $now['assets'], route('assets.index')], ['Utang', $position->debt, route('debts.index')]] as [$l, $v, $url])
                <a href="{{ $url }}" class="bg-card p-4 hover:bg-raised last:max-lg:col-span-2"><dt class="text-sm text-soft">{{ $l }}</dt><dd class="num mt-1 text-lg font-semibold wrap-anywhere">{{ money($v) }}</dd></a>
            @endforeach
        </dl>
    </section>

    <section class="min-w-0 lg:col-span-3" aria-labelledby="acc">
        <div class="mb-2 flex items-center justify-between"><h2 id="acc" class="font-semibold">Rekening</h2><a href="{{ route('accounts.index') }}" class="inline-flex min-h-11 items-center text-sm text-soft underline">Semua rekening</a></div>
        <div class="-mx-4 flex snap-x scroll-px-4 gap-3 overflow-x-auto px-4 pb-1 lg:mx-0 lg:grid lg:grid-cols-4 lg:overflow-visible lg:px-0">
            @foreach ($accounts as $a)
                <a href="{{ $a->type === 'credit' ? route('credit.show', $a->id) : route('transactions.index', ['account' => $a->id, 'month' => today()->format('Y-m')]) }}" class="card flex w-48 shrink-0 snap-start flex-col gap-4 hover:bg-raised lg:w-auto">
                    <span class="flex items-center gap-2.5 text-sm text-soft"><x-brand :account="$a" size="size-9" /><span class="line-clamp-2 min-w-0 leading-tight">{{ $a->name }}</span></span>
                    <span class="num text-lg font-semibold {{ $a->balance < 0 ? 'text-bad' : '' }}">{{ money($a->balance) }}</span>
                </a>
            @endforeach
        </div>
    </section>

    <div class="flex min-w-0 flex-col gap-4 lg:col-span-2">
    <section class="card min-w-0" aria-labelledby="own">
        <h2 id="own" class="font-semibold">Rincian kekayaan, utang, dan modal</h2>
        @if ($position->asset > 0)<div class="mt-4 flex h-5 gap-0.5" role="presentation">@foreach ($groups as [$k, $l, $r, $n])@php($v = array_sum(array_column($position->groups[$k], 'value')))@if ($v > 0)<span class="min-w-1 rounded-sm" style="flex:{{ round($v / $position->asset * 100, 2) }} 1 0;background:var(--cat-{{ $n }})" title="{{ $l }} {{ money($v) }}"></span>@endif @endforeach</div>@endif
        <div class="mt-3 grid grid-cols-1 gap-x-10 lg:grid-cols-2">
            <div><h3 class="text-sm font-semibold text-soft">Kekayaan terdiri dari</h3>
                @foreach ($groups as [$k, $l, $r, $n])
                    @php($rows = $position->groups[$k])
                    @continue(! $rows)
                    @php($v = array_sum(array_column($rows, 'value')))
                    <details class="border-b border-line last:border-0"><summary class="flex min-h-12 items-center gap-2 text-sm"><i class="size-2.5 shrink-0 rounded-full" style="background:var(--cat-{{ $n }})"></i><span class="min-w-0 flex-1 font-semibold">{{ $l }} <span class="font-normal whitespace-nowrap text-soft">{{ $share($v, $position->asset) }}</span></span><span class="num font-semibold tabular-nums">{{ money($v) }}</span><x-icon name="chevron-right" size="16" class="chev text-soft transition-transform" /></summary>
                        <ul class="pb-3 text-sm">@foreach ($rows as $i)<li class="flex min-h-9 items-center gap-2 pl-4.5">@if ($acc = $byId[$i->account] ?? null)<x-brand :account="$acc" size="size-7 text-[0.6rem]! rounded-lg!" />@endif<span class="min-w-0 flex-1 wrap-anywhere">{{ $i->name }}</span><span class="tabular-nums">{{ money($i->value) }}</span></li>@endforeach<li class="pl-4.5"><a class="inline-flex min-h-9 items-center text-soft underline" href="{{ route($r) }}">Buka {{ mb_strtolower($l) }}</a></li></ul></details>
                @endforeach
            </div>
            <div class="max-lg:mt-5"><h3 class="text-sm font-semibold text-soft">Dibiayai dari</h3>
                <details class="border-b border-line"><summary class="flex min-h-12 items-center gap-2 text-sm"><span class="min-w-0 flex-1 font-semibold">Utang <span class="font-normal whitespace-nowrap text-soft">{{ $share($position->debt, $position->asset) }}</span></span><span class="num font-semibold tabular-nums">{{ money($position->debt) }}</span><x-icon name="chevron-right" size="16" class="chev text-soft transition-transform" /></summary>
                    <ul class="pb-3 text-sm">@forelse ($position->debts as $i)<li class="flex min-h-9 items-center gap-2">@if ($acc = $byId[$i->account] ?? null)<x-brand :account="$acc" size="size-7 text-[0.6rem]! rounded-lg!" />@endif<span class="min-w-0 flex-1 wrap-anywhere">{{ $i->name }}</span><span class="tabular-nums">{{ money($i->value) }}</span></li>@empty<li class="text-soft">Tidak ada utang.</li>@endforelse<li><a class="inline-flex min-h-9 items-center text-soft underline" href="{{ route('debts.index') }}">Buka utang</a></li></ul></details>
                <details><summary class="flex min-h-12 items-center gap-2 text-sm"><span class="min-w-0 flex-1 font-semibold">Modal bersih <span class="font-normal whitespace-nowrap text-soft">{{ $share($position->equity, $position->asset) }}</span></span><span class="num font-semibold tabular-nums">{{ money($position->equity) }}</span><x-icon name="chevron-right" size="16" class="chev text-soft transition-transform" /></summary>
                    <ul class="pb-3 text-sm">@foreach ($position->capital as $l => $v)<li class="flex min-h-9 items-center gap-2"><span class="min-w-0 flex-1">{{ $l }}</span><span class="tabular-nums">{{ money($v) }}</span></li>@endforeach<li><a class="inline-flex min-h-9 items-center text-soft underline" href="{{ route('reports.show', 'posisi-keuangan') }}">Buka laporan posisi keuangan</a></li></ul></details>
            </div>
        </div>
    </section>
    <section class="card flex min-w-0 flex-1 flex-col" aria-labelledby="cash">
        <div class="mb-1 flex flex-wrap items-center justify-between gap-2"><h2 id="cash" class="font-semibold">Arus kas 6 bulan</h2><p class="flex gap-4 text-sm text-soft">@foreach ($cash['series'] as $s)<span class="flex items-center gap-1.5"><i class="size-2.5 rounded-full" style="background:var({{ $s['color'] }})"></i>{{ $s['label'] }}</span>@endforeach</p></div>
        <p class="text-sm text-soft">{{ $kept < 0 ? 'Kurang' : 'Sisa' }} <span class="num font-semibold text-ink">{{ money(abs($kept)) }}</span>{{ $earned > 0 ? ', '.$share(abs($kept), $earned).' dari pemasukan' : '' }}</p>
        <div class="relative mt-4 min-h-64 flex-1"><canvas class="absolute inset-0" data-chart="{{ json_encode($cash) }}" role="img" aria-label="Grafik pemasukan dan pengeluaran 6 bulan terakhir"></canvas></div>
        <details class="mt-3"><summary class="inline-flex min-h-8 items-center text-sm text-soft underline">Lihat tabel</summary><table class="table mt-2"><thead><tr><th>Bulan</th><th class="r">Masuk</th><th class="r">Keluar</th></tr></thead><tbody>@foreach (array_reverse($months) as $r)<tr><td>{{ $r->month->translatedFormat('M Y') }}</td><td class="r">{{ money($r->income) }}</td><td class="r">{{ money($r->expense) }}</td></tr>@endforeach</tbody></table></details>
    </section>
    </div>
    <div class="flex min-w-0 flex-col gap-4">
    <section class="card" aria-labelledby="cat">
        <h2 id="cat" class="font-semibold">Uang keluar ke mana</h2>
        @if ($spent > 0)
            <x-gauge class="mx-auto my-5 w-full max-w-56" :parts="$categories->map(fn ($c, $i) => [$c->total, 'var(--cat-'.($c->id === null && $c->name === 'Lainnya' ? 6 : $i + 1).')', $c->name.' '.money($c->total)])->all()" label="Pembagian pengeluaran bulan ini per kategori"><span class="text-xs text-soft">Total</span><span class="num text-lg font-bold">{{ money_short($spent) }}</span></x-gauge>
            <ul class="flex flex-col gap-2 text-sm">@foreach ($categories as $i => $c)<li class="flex items-center gap-2"><i class="size-2.5 shrink-0 rounded-full" style="background:var(--cat-{{ $c->id === null && $c->name === 'Lainnya' ? 6 : $i + 1 }})"></i><span class="min-w-0 flex-1 truncate">{{ $c->name }}</span><span class="text-soft tabular-nums">{{ round($c->total / $spent * 100) }}%</span><span class="num min-w-18 text-right font-semibold whitespace-nowrap tabular-nums">{{ money_short($c->total) }}</span></li>@endforeach</ul>
        @else<p class="mt-2 text-soft">Belum ada pengeluaran bulan ini.</p>@endif
    </section>
    <section class="card min-w-0" aria-labelledby="cal">
        <h2 id="cal" class="font-semibold">Belanja harian {{ today()->translatedFormat('F') }}</h2>
        <p class="num mt-1 text-xl font-bold wrap-anywhere">{{ money(array_sum($daily)) }}</p>
        <div class="mt-3 h-44"><canvas data-chart="{{ json_encode($bars) }}" role="img" aria-label="Grafik pengeluaran per hari bulan ini"></canvas></div>
        <p class="mt-2 flex gap-4 text-xs text-soft">@foreach ([['--series-out', 'Hari kerja'], ['--series-in', 'Akhir pekan']] as [$c, $l])<span class="flex items-center gap-1.5"><i class="size-2 rounded-full" style="background:var({{ $c }})"></i>{{ $l }}</span>@endforeach</p>
        <details class="mt-1"><summary class="inline-flex min-h-8 items-center text-sm text-soft underline">@if ($peak > 0)Tertinggi tanggal {{ array_search($peak, $daily) }}, {{ money_short($peak) }}@else Belum ada belanja @endif</summary><table class="table mt-2"><tbody>@foreach (array_filter($daily) as $d => $v)<tr><td>{{ $d }} {{ today()->translatedFormat('F') }}</td><td class="r">{{ money($v) }}</td></tr>@endforeach</tbody></table></details>
    </section>
    </div>

    <section class="card min-w-0 lg:col-span-3" aria-labelledby="ana">
        <div class="flex items-center justify-between gap-3"><h2 id="ana" class="font-semibold">Analisa keuangan</h2><a href="{{ route('analysis') }}" class="inline-flex min-h-8 items-center text-sm text-soft underline">Lihat semua</a></div>
        @php($score = $consultant->now->score)
        <div class="mt-3 grid grid-cols-1 gap-x-8 gap-y-4 lg:grid-cols-2">
            <div><p class="flex flex-wrap items-baseline gap-x-3"><span class="num text-4xl font-bold">{{ $score['value'] ?? '-' }}</span><span class="text-soft">dari 100</span><span class="font-display font-semibold">{{ $score['name'] ?? 'Belum bisa dinilai' }}</span></p>
                <p class="mt-2">{{ $consultant->summary() }}</p>
                <dl class="mt-4 grid grid-cols-2 gap-3">
                    @foreach (['spending', 'saving', 'reserve', 'instalment'] as $k)
                        @php($r = $consultant->ratios[$k])
                        <div class="rounded-xl bg-raised p-3"><dt class="text-sm text-soft">{{ $r['name'] }}</dt><dd class="flex flex-wrap items-center justify-between gap-x-2 gap-y-1.5"><span class="num text-xl font-bold">{{ $r['text'] }}</span><x-status :value="$r['status']" /></dd></div>
                    @endforeach
                    @foreach (['roi' => 'ROI investasi', 'roe' => 'ROE modal'] as $k => $l)
                        @php($r = $returns->get($k))
                        <div class="rounded-xl bg-raised p-3"><dt class="text-sm text-soft">{{ $l }}</dt><dd class="flex flex-wrap items-center justify-between gap-x-2 gap-y-1.5"><span class="num text-xl font-bold">{{ Analysis::text($r) }}</span><x-status :value="$r->status" /></dd></div>
                    @endforeach
                </dl></div>
            <div><h3 class="text-sm font-semibold text-soft">Prioritas bulan ini</h3><ol class="divide-y divide-line">@foreach (array_slice($consultant->advisor->items, 0, 3) as $n => $i)<x-priority compact :item="$i" :n="$n + 1" />@endforeach</ol></div>
        </div>
    </section>

    @if ($insights)
        <section class="lg:col-span-3" aria-label="Catatan bulan ini"><ul class="grid gap-3 sm:grid-cols-3">
            @foreach ($insights as $i)<li><a href="{{ $i->url }}" class="card flex h-full items-center gap-3 p-4! hover:border-accent"><span class="inline-flex size-10 shrink-0 items-center justify-center rounded-full bg-accent text-on-accent"><x-icon :name="$i->icon" /></span><span class="min-w-0"><span class="block font-semibold wrap-anywhere">{{ $i->title }}</span><span class="block text-sm text-soft">{{ $i->text }}</span></span></a></li>@endforeach
        </ul></section>
    @endif

    <section class="card" aria-labelledby="who">
        <h2 id="who" class="mb-4 font-semibold">Untuk siapa</h2>
        @forelse ($people as $p)
            <div class="mb-4 flex items-center gap-3 last:mb-0"><span class="badge size-10 rounded-full"><x-icon :name="$p->icon" /></span><div class="min-w-0 flex-1"><p class="mb-1.5 flex justify-between gap-3 text-sm"><span class="truncate font-semibold">{{ $p->name }}</span><span class="num tabular-nums">{{ money($p->total) }}</span></p><div class="bar"><i style="width:{{ round($p->total / $people->max('total') * 100, 1) }}%;background:var(--series-out)"></i></div></div></div>
        @empty<p class="text-soft">Belum ada pengeluaran bulan ini.</p>@endforelse
    </section>

    <section class="card flex flex-col" aria-labelledby="goal">
        <div class="flex items-center justify-between"><h2 id="goal" class="font-semibold">Daya tahan & target</h2><a href="{{ route('goals.index') }}" class="inline-flex min-h-8 items-center text-sm text-soft underline">Atur</a></div>
        <p class="mt-3"><span class="num text-4xl font-bold">{{ $runway === null ? '0' : qty($runway, 1) }}</span> <span class="text-soft">bulan</span></p>
        <p class="hint mt-0">{{ $runway === null ? 'Dihitung setelah ada pengeluaran satu bulan penuh.' : 'Lama uang siap pakai cukup untuk pengeluaran dan cicilan rata-rata, tanpa pemasukan.' }}</p>
        <div class="mt-3 flex gap-1" role="img" aria-label="{{ qty($runway ?? 0, 1) }} dari {{ $goal = $consultant->now->sum['target'] }} bulan yang disarankan">@for ($i = 0; $i < $goal; $i++)<span class="h-2 flex-1 overflow-hidden rounded-full bg-raised"><i class="block h-full rounded-full" style="width:{{ round(max(0, min(1, ($runway ?? 0) - $i)) * 100) }}%;background:var(--series-in)"></i></span>@endfor</div>
        <p class="mt-1 text-xs text-soft">Patokan {{ $goal }} bulan</p>
        <div class="mt-5 grid grid-cols-3 gap-2">
            @foreach ($goals as $g)
                @php($pct = $g->target_amount > 0 ? min(100, floor((float) $g->entries_sum_amount / $g->target_amount * 100)) : 0)
                <a href="{{ route('goals.show', $g->id) }}" class="rounded-xl py-1 text-center text-xs hover:bg-raised"><x-donut class="mx-auto mb-1.5 size-16" width="3.4" :max="100" :parts="[[$pct, 'var(--series-out)', $pct.'%']]" :label="$g->name.' '.$pct.'%'"><span class="num text-sm font-bold">{{ $pct }}%</span></x-donut><span class="block wrap-anywhere">{{ $g->name }}</span></a>
            @endforeach
        </div>
        @if ($goals->isEmpty())@allowed('goals.create')<a class="btn btn-quiet mt-auto" href="{{ route('goals.create') }}"><x-icon name="plus" size="18" />Buat target</a>@endallowed @endif
    </section>

    <section class="card" aria-labelledby="inv">
        <div class="flex items-center justify-between"><h2 id="inv" class="font-semibold">Investasi</h2><a href="{{ route('investments.index') }}" class="inline-flex min-h-8 items-center text-sm text-soft underline">Semua</a></div>
        @if ($invest->rows->isEmpty())<p class="mt-3 text-sm">Belum ada investasi. @allowed('investments.create')<a class="underline" href="{{ route('investments.create') }}">Tambah investasi</a>@endallowed</p>
        @else
            <p class="num mt-2 text-2xl font-bold wrap-anywhere">{{ money($invest->value) }}</p>
            <p class="mt-1 flex items-center gap-1.5 text-sm text-soft"><x-icon class="text-accent-ink" :name="$invest->gain >= 0 ? 'arrow-up-right' : 'arrow-down-left'" size="16" />{{ $invest->gain >= 0 ? 'Naik' : 'Turun' }} {{ money(abs($invest->gain)) }}{{ $invest->cost > 0 ? ' ('.qty(abs($invest->gain) / $invest->cost * 100, 1).'%)' : '' }}</p>
            <ul class="mt-4 text-sm">@foreach ($invest->rows as $r)<li class="border-t border-line"><a href="{{ route('investments.show', $r->id) }}" class="flex min-h-12 items-center gap-3 hover:underline"><x-icon :name="Labels::INVESTMENT_ICON[$r->type]" size="18" class="text-accent-ink" /><span class="min-w-0 flex-1 py-2"><span class="block">{{ $r->name }}</span><span class="block text-soft tabular-nums">{{ abs($r->gain) < 0.5 ? 'Tetap' : ($r->gain > 0 ? 'Naik ' : 'Turun ').money_short(abs($r->gain)) }}</span></span><span class="num font-semibold whitespace-nowrap tabular-nums">{{ money_short($r->value) }}</span></a></li>@endforeach</ul>
        @endif
    </section>

    <section class="card lg:col-span-2" aria-labelledby="recent">
        <div class="mb-1 flex items-center justify-between"><h2 id="recent" class="font-semibold">Transaksi terbaru</h2><a href="{{ route('transactions.index') }}" class="inline-flex min-h-11 items-center text-sm text-soft underline">Semua transaksi</a></div>
        @forelse ($recent as $tx)
            <x-tx-row :tx="$tx" :left="$due[$tx->id] ?? null" />
        @empty
            <p class="py-4 text-soft">Belum ada transaksi. Tekan tombol tambah untuk mencatat yang pertama.</p>
        @endforelse
    </section>

    <div class="flex min-w-0 flex-col gap-4">
    <section class="card" aria-labelledby="up">
        <h2 id="up" class="mb-2 font-semibold">Tagihan 30 hari ke depan</h2>
        @forelse ($upcoming as $u)
            <a href="{{ $u->url }}" class="-mx-2 flex items-center gap-3 rounded-xl px-2 py-2 hover:bg-raised"><span class="flex size-11 shrink-0 flex-col items-center justify-center rounded-xl bg-raised leading-tight">@if ($u->date)<span class="num font-bold">{{ $u->date->day }}</span><span class="text-xs text-soft">{{ $u->date->translatedFormat('M') }}</span>@else<x-icon name="credit-card" class="text-accent-ink" />@endif</span><span class="min-w-0 flex-1"><span class="block truncate font-semibold">{{ $u->name }}</span><span class="block text-sm text-soft tabular-nums">{{ money($u->amount) }}</span></span><x-icon name="chevron-right" size="16" class="text-soft" /></a>
        @empty
            <p class="text-soft">Tidak ada tagihan terjadwal. @allowed('recurring.create')<a class="underline" href="{{ route('recurring.create') }}">Tambah transaksi rutin</a>@endallowed</p>
        @endforelse
    </section>
    <section class="card" aria-labelledby="bud">
        <div class="mb-3 flex items-center justify-between"><h2 id="bud" class="font-semibold">Anggaran bulan ini</h2><a href="{{ route('budgets.index') }}" class="inline-flex min-h-8 items-center text-sm text-soft underline">Semua</a></div>
        @forelse ($budgets as $r)
            <div class="mb-4 last:mb-0"><p class="mb-1.5 flex justify-between gap-3 text-sm"><span class="truncate">{{ $r->category->name }}</span><span class="tabular-nums {{ $r->spent > $r->budget ? 'font-semibold text-bad' : 'text-soft' }}">{{ $r->spent > $r->budget ? 'Lewat '.money($r->spent - $r->budget) : 'Sisa '.money($r->budget - $r->spent) }}</span></p><x-bar :value="$r->spent" :max="$r->budget" :over="$r->spent > $r->budget" /></div>
        @empty
            <p class="text-soft">Belum ada anggaran. <a class="underline" href="{{ route('budgets.index') }}">Atur anggaran</a></p>
        @endforelse
    </section>
    </div>
</div>
@endsection
