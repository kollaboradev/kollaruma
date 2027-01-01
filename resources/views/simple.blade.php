@extends('layouts.app')
@section('title', 'Beranda')
{{-- Beranda sederhana untuk anak dan peran tanpa izin melihat analisa. --}}
@section('content')
<header class="mb-5 flex flex-wrap items-end justify-between gap-4"><x-greeting />
    @if (may('transactions.create'))<div class="grid w-full grid-cols-2 gap-2 sm:w-auto" role="group" aria-label="Catat cepat">@foreach ([['expense', 'Uang keluar', 'shopping-bag'], ['income', 'Uang masuk', 'arrow-down-left']] as [$t, $l, $i])<button type="button" x-data @click="$dispatch('tx-type', '{{ $t }}'); $store.sheet.open = true" class="quick px-5"><x-icon :name="$i" class="text-accent-ink" />{{ $l }}</button>@endforeach</div>@endif
</header>
@if ($child)<p class="mb-4 flex items-start gap-3 rounded-card border border-line bg-card p-4"><x-icon name="users" class="text-accent-ink" /><span>Orang tuamu bisa melihat uang saku, transaksi, dan targetmu di sini.</span></p>@endif
<div class="grid grid-cols-1 gap-4 lg:grid-cols-2">
    @if ($accounts !== null)<section class="hero"><h2 class="font-sans text-base font-semibold" style="color:var(--hero-soft)">{{ $child ? 'Uang saku' : 'Saldo rekening' }}</h2>
        <p class="num mt-1 font-display text-[clamp(2rem,9vw,2.75rem)] leading-tight font-bold tracking-tight wrap-anywhere">{{ money($accounts->sum('balance')) }}</p>
        <dl class="mt-4 grid grid-cols-2 gap-3 text-sm"><div><dt style="color:var(--hero-soft)">Masuk bulan ini</dt><dd class="num text-lg font-semibold">{{ money($flow['income'] ?? 0) }}</dd></div><div><dt style="color:var(--hero-soft)">Keluar bulan ini</dt><dd class="num text-lg font-semibold">{{ money($flow['expense'] ?? 0) }}</dd></div></dl>
        @if ($accounts->isEmpty() && may('accounts.create'))<a class="btn btn-quiet mt-4" href="{{ route('accounts.create') }}">Tambah tempat uang</a>@elseif ($accounts->isEmpty() && $child)<p class="mt-4">Minta orang tuamu membuat rekening untuk uang sakumu.</p>@endif</section>@endif
    @if ($goals !== null)<section class="card"><div class="flex items-center justify-between"><h2 class="font-semibold">{{ $child ? 'Target tabungan' : 'Target' }}</h2><a class="inline-flex min-h-8 items-center text-sm text-soft underline" href="{{ route('goals.index') }}">Semua</a></div>
        @forelse ($goals as $g)
            <a href="{{ route('goals.show', $g->id) }}" class="-mx-2 mt-2 block rounded-xl px-2 py-2 hover:bg-raised"><span class="mb-1.5 flex justify-between gap-3"><span class="truncate font-semibold">{{ $g->name }}</span><span class="num font-semibold">{{ $g->target_amount > 0 ? floor(min(100, $g->entries_sum_amount / $g->target_amount * 100)) : 0 }}%</span></span><x-bar :value="(float) $g->entries_sum_amount" :max="$g->target_amount" /><span class="mt-1 block text-sm text-soft">{{ money($g->entries_sum_amount) }} dari {{ money($g->target_amount) }}</span></a>
        @empty<p class="mt-3 text-soft">Belum ada target.</p>@if (may('goals.create'))<a class="btn btn-quiet mt-3" href="{{ route('goals.create') }}"><x-icon name="plus" size="18" />Buat target</a>@endif @endforelse</section>@endif
    @if ($recent !== null)<section class="card lg:col-span-2"><div class="mb-1 flex items-center justify-between"><h2 class="font-semibold">Transaksi terbaru</h2><a href="{{ route('transactions.index') }}" class="inline-flex min-h-11 items-center text-sm text-soft underline">Semua transaksi</a></div>
        @forelse ($recent as $tx)<x-tx-row :tx="$tx" />@empty<p class="py-4 text-soft">Belum ada transaksi.</p>@endforelse</section>@endif
</div>
@endsection
