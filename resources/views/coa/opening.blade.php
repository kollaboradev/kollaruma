@extends('layouts.app')
@section('title', 'Saldo awal')
@php use App\Support\Labels; @endphp
@section('content')
<div class="mx-auto max-w-2xl"><x-page title="Saldo awal" :back="route('coa.index')" />
<form method="post" action="{{ route('opening.update') }}" data-opening="{{ json_encode(['symbol' => config('finance.symbol'), 'owned' => array_sum(array_column($owned, 0))]) }}" class="flex flex-col gap-4">@csrf @method('put')
    <section class="card"><label class="label" for="date">Mulai mencatat per tanggal</label><input class="input" type="date" id="date" name="date" value="{{ old('date', $date) }}" max="{{ $latest }}" required><p class="hint">Isi saldo pada tanggal ini. Paling lambat {{ \Illuminate\Support\Carbon::parse($latest)->translatedFormat('j F Y') }}, yaitu tanggal transaksi pertama.</p></section>
    <section class="card flex flex-col gap-4"><div class="flex items-center justify-between gap-3"><h2 class="font-semibold">Rekening</h2><a class="btn btn-quiet" href="{{ route('accounts.create') }}"><x-icon name="plus" size="18" />Tambah</a></div>
        @foreach ($accounts as $a)
            @php($credit = $a->type === 'credit')
            <div data-sign="{{ $credit ? -1 : 1 }}"><label class="label" for="acc-{{ $a->id }}">{{ $a->name }} <span class="font-normal text-soft">{{ $credit ? '(tagihan yang belum dibayar)' : '('.Labels::ACCOUNT[$a->type].')' }}</span></label><x-money-input name="accounts[{{ $a->id }}]" id="acc-{{ $a->id }}" :value="old('accounts.'.$a->id, $credit ? 0.0 - (float) $a->opening_balance : (float) $a->opening_balance)" /></div>
        @endforeach</section>
    <section class="card flex flex-col gap-4"><div class="flex items-center justify-between gap-3"><h2 class="font-semibold">Akun lain</h2><a class="btn btn-quiet" href="{{ route('ledger.create') }}"><x-icon name="plus" size="18" />Tambah</a></div>
        @forelse ($ledger as $a)
            <div @if ($a->type !== 'equity') data-sign="{{ $a->type === 'asset' ? 1 : -1 }}" @endif><label class="label" for="led-{{ $a->id }}">{{ $a->code }} {{ $a->name }} <span class="font-normal text-soft">({{ $a->section }})</span></label><x-money-input name="ledger[{{ $a->id }}]" id="led-{{ $a->id }}" :value="old('ledger.'.$a->id, (float) $a->opening_balance)" /></div>
        @empty<p class="text-sm text-soft">Untuk uang muka, titipan, dan akun lain yang tidak punya menu sendiri.</p>@endforelse</section>
    <section class="card"><h2 class="font-semibold">Yang sudah dimiliki sebelumnya</h2><p class="hint">Diisi satu per satu di menunya supaya rinciannya lengkap. Pilih "sudah dimiliki" atau kosongkan rekeningnya.</p>
        @foreach ($owned as $name => [$v, $route, $label])<div class="flex items-center gap-3 border-t border-line py-2.5 first-of-type:mt-2"><span class="flex-1">{{ $name }}</span><span class="num font-semibold tabular-nums">{{ money(abs($v)) }}</span><a class="btn btn-quiet px-3 text-sm" href="{{ route($route) }}" aria-label="{{ $label }}">Tambah</a></div>@endforeach</section>
    <section class="card"><div class="flex items-center justify-between gap-3"><span class="font-semibold">Kekayaan bersih awal</span><span class="num text-lg font-bold tabular-nums" data-capital aria-live="polite"></span></div><p class="hint">Dihitung otomatis: aset dikurangi utang. Karena itu laporan selalu seimbang. Akun pendapatan dan beban mulai dari nol.</p></section>
    <button class="btn btn-primary text-base">Simpan saldo awal</button>
</form></div>
@endsection
