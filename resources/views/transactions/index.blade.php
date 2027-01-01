@extends('layouts.app')
@section('title', 'Transaksi')
@php
    use App\Support\Labels;
    $m = $filter['month'] ? \Illuminate\Support\Carbon::createFromFormat('!Y-m', $filter['month']) : null;
    $link = fn ($month) => route('transactions.index', array_filter(['month' => $month] + $filter));
    $active = count(array_filter([$filter['type'], $filter['account'], $filter['category'], $filter['beneficiary'], $filter['by'], $filter['q']]));
@endphp
@section('content')
<x-page title="Transaksi">
    @allowed('transactions.export')<a class="btn btn-quiet" href="{{ route('transactions.export', ['month' => $filter['month'] ?? ''] + array_filter($filter)) }}"><x-icon name="download" size="18" />Unduh CSV</a>@endallowed
</x-page>
<div class="mb-4 flex items-center justify-between gap-2">
    @if ($m)
        <a class="icon-btn" href="{{ $link($m->copy()->subMonth()->format('Y-m')) }}" aria-label="Bulan sebelumnya"><x-icon name="chevron-left" /></a>
        <h2 class="text-lg font-semibold">{{ $m->translatedFormat('F Y') }}</h2>
        <a class="icon-btn {{ $m->isSameMonth(today()) ? 'invisible' : '' }}" href="{{ $link($m->copy()->addMonth()->format('Y-m')) }}" aria-label="Bulan berikutnya"><x-icon name="chevron-right" /></a>
    @else
        <h2 class="text-lg font-semibold">Semua bulan</h2><a class="underline" href="{{ $link(today()->format('Y-m')) }}">Bulan ini saja</a>
    @endif
</div>
<details class="card mb-4" @if ($active) open @endif>
    <summary class="flex min-h-7 items-center gap-2 font-semibold"><x-icon name="sliders-horizontal" size="18" />Cari dan saring @if ($active)<span class="font-normal text-soft">({{ $active }} aktif)</span>@endif</summary>
    <form class="mt-4 grid gap-3 sm:grid-cols-3">
        <div><label class="label" for="q">Keterangan</label><input class="input" id="q" name="q" type="search" value="{{ $filter['q'] }}"></div>
        <div><label class="label" for="fm">Bulan (kosong = semua)</label><input class="input" id="fm" name="month" type="month" value="{{ $filter['month'] }}"></div>
        @foreach ([['type', 'Jenis', Labels::TRANSACTION], ['account', 'Rekening', $accounts], ['category', 'Kategori', $categories->mapWithKeys(fn ($c) => [$c->id => ($c->parent_id ? ' ' : '').$c->name])], ['beneficiary', 'Untuk siapa', $beneficiaries], ...($people->count() > 1 ? [['by', 'Dicatat oleh', $people]] : [])] as [$n, $l, $o])
            <div><label class="label" for="f-{{ $n }}">{{ $l }}</label><select class="input" id="f-{{ $n }}" name="{{ $n }}"><option value="">Semua</option>@foreach ($o as $k => $t)<option value="{{ $k }}" @selected((string) $filter[$n] === (string) $k)>{{ $t }}</option>@endforeach</select></div>
        @endforeach
        <div class="flex gap-2 sm:col-span-3"><button class="btn btn-primary"><x-icon name="search" size="18" />Terapkan</button><a class="btn btn-quiet" href="{{ route('transactions.index') }}">Hapus saringan</a></div>
    </form>
</details>
<dl class="mb-4 grid grid-cols-2 gap-px overflow-hidden rounded-card border border-line bg-line sm:grid-cols-3">
    <div class="bg-card p-4"><dt class="text-sm text-soft">Pemasukan</dt><dd class="num font-semibold wrap-anywhere">{{ money($income) }}</dd></div>
    <div class="bg-card p-4"><dt class="text-sm text-soft">Pengeluaran</dt><dd class="num font-semibold wrap-anywhere">{{ money($expense) }}</dd></div>
    <div class="bg-card p-4 max-sm:col-span-2"><dt class="text-sm text-soft">Selisih</dt><dd class="num font-semibold wrap-anywhere">{{ money($income - $expense) }}</dd></div>
</dl>
@if ($transactions->isEmpty())
    <x-empty icon="arrow-left-right" title="Tidak ada transaksi">{{ $active ? 'Coba longgarkan saringannya.' : 'Transaksi yang dicatat pada bulan ini akan muncul di sini.' }}</x-empty>
@else
    <div class="card">
        @foreach ($transactions->groupBy(fn ($t) => $t->date->toDateString()) as $day => $rows)
            <h3 class="border-b border-line pb-1.5 text-sm text-soft {{ $loop->first ? '' : 'mt-4' }}">{{ $rows[0]->date->translatedFormat('l, j F') }}{{ $m ? '' : ' '.$rows[0]->date->year }}</h3>
            @foreach ($rows as $tx)<x-tx-row :tx="$tx" :left="$due[$tx->id] ?? null" />@endforeach
        @endforeach
    </div>
    @if ($transactions->hasPages())
        <nav aria-label="Halaman" class="mt-4 flex items-center justify-between">
            @if ($transactions->previousPageUrl())<a class="btn btn-quiet" href="{{ $transactions->previousPageUrl() }}">Lebih baru</a>@else<span></span>@endif
            <span class="text-sm text-soft">Halaman {{ $transactions->currentPage() }} dari {{ $transactions->lastPage() }}</span>
            @if ($transactions->nextPageUrl())<a class="btn btn-quiet" href="{{ $transactions->nextPageUrl() }}">Lebih lama</a>@else<span></span>@endif
        </nav>
    @endif
@endif
@endsection
