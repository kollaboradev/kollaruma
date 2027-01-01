@extends('layouts.app')
@section('title', $account->name)
@php
    $open = $bill['items']->where('left', '>', 0);
    $spent = $bill['items']->sum('amount');
    $interest = $payments->sum('interest');
    $day = fn ($d) => $d ? \Illuminate\Support\Carbon::parse($d)->translatedFormat('j M Y') : 'Sebelum mulai mencatat';
    $tenor = fn ($i) => ($p = $payments->where('transaction_id', $i->tx?->id)->whereNotNull('transaction_id')->last()) && $p->principal > 0 ? max(1, (int) round($i->amount / $p->principal)) : 1;
@endphp
@section('content')
<x-page :title="$account->name" :back="route('accounts.index')">@allowed('accounts.edit', $account)<a class="btn btn-quiet" href="{{ route('accounts.edit', $account->id) }}"><x-icon name="pencil" size="18" />Ubah</a>@endallowed</x-page>
<div class="grid grid-cols-1 items-start gap-4 lg:grid-cols-2">
    <section class="card"><x-brand :account="$account" class="float-right" /><p class="text-sm text-soft">Tagihan belum dibayar</p><p class="num mt-1 text-3xl font-bold tabular-nums wrap-anywhere">{{ money($bill['total']) }}</p>
        <dl class="mt-5 grid grid-cols-2 gap-4"><div><dt class="text-sm text-soft">Total belanja</dt><dd class="num font-semibold tabular-nums">{{ money($spent) }}</dd></div><div><dt class="text-sm text-soft">Bunga yang sudah dibayar</dt><dd class="num font-semibold tabular-nums">{{ money($interest) }}</dd></div></dl>
        <p class="hint mt-4">Belanja dicatat seperti biasa lewat Catat transaksi dengan memilih Bayar dari {{ $account->name }}.</p></section>
    @if ($bill['total'] > 0)
        @allowed('credit.pay', $account)<form method="post" action="{{ route('credit.pay', $account->id) }}" data-spend="{{ spend_spec([['paid']]) }}" data-credit="{{ config('finance.symbol') }}" id="bayar" class="card flex scroll-mt-4 flex-col gap-3">@csrf
            <h2 class="font-semibold">Bayar tagihan</h2>
            <div><label class="label" for="transaction_id">Belanja yang dibayar</label><select class="input" id="transaction_id" name="transaction_id">
                @foreach ($open->filter(fn ($i) => $i->tx) as $i)<option value="{{ $i->tx->id }}" data-left="{{ $i->left }}" data-amount="{{ $i->amount }}" data-tenor="{{ $tenor($i) }}" @selected(old('transaction_id', request('belanja')) === $i->tx->id)>{{ $i->name }}, {{ $day($i->date) }}, sisa {{ money($i->left) }}</option>@endforeach
                <option value="" data-left="{{ $bill['total'] }}" @selected(old('_token') && ! old('transaction_id'))>Seluruh tagihan, {{ money($bill['total']) }}</option></select></div>
            <div data-tenor-field><label class="label" for="tenor">Cara bayar</label><select class="input" id="tenor">@foreach ([1, 2, 3, 6, 9, 12, 18, 24] as $n)<option value="{{ $n }}">{{ $n === 1 ? 'Sekali lunas' : "Cicilan $n kali" }}</option>@endforeach</select></div>
            <div><label class="label" for="paid">Jumlah yang dibayar</label><x-money-input name="paid" :value="old('paid')" required /><p class="hint">Isi sesuai tagihan, termasuk bunga dan biayanya.</p></div>
            <input type="hidden" name="principal" value="{{ old('principal') }}">
            <dl class="rounded-xl bg-raised px-4 py-3" aria-live="polite"><div class="flex justify-between gap-3"><dt>Harga belanja</dt><dd class="num tabular-nums" data-principal></dd></div><div class="mt-1 flex justify-between gap-3 font-semibold"><dt>Beban bunga paylater</dt><dd class="num tabular-nums" data-interest></dd></div></dl>
            <div><label class="label" for="pacc">Bayar dari</label><select class="input" id="pacc" name="account_id" required>@foreach ($accounts as $a)<option value="{{ $a->id }}" @selected(old('account_id') === $a->id)>{{ $a->name }}</option>@endforeach</select><p class="hint" data-left aria-live="polite"></p></div>
            <div><label class="label" for="pdate">Tanggal bayar</label><input class="input" type="date" id="pdate" name="date" value="{{ old('date', today()->toDateString()) }}" max="{{ today()->toDateString() }}" required></div>
            <button class="btn btn-primary">Simpan pembayaran</button></form>@endallowed
    @endif
    <section class="card lg:col-span-2"><h2 class="mb-1 font-semibold">Belanja</h2>
        @forelse ($bill['items']->reverse() as $i)
            <div class="border-t border-line py-3 first-of-type:border-t-0"><div class="flex items-start justify-between gap-3"><div class="min-w-0"><p class="font-semibold wrap-anywhere">{{ $i->name }}</p><p class="text-sm text-soft">{{ $day($i->date) }}</p></div><span class="shrink-0 text-sm font-semibold {{ $i->left > 0 ? 'text-bad' : 'text-good' }}">{{ $i->left > 0 ? 'Sisa '.money($i->left) : 'Lunas' }}</span>@if ($i->tx && $i->left > 0)<a class="btn btn-quiet -mt-2 px-3" href="{{ route('credit.show', [$account->id, 'belanja' => $i->tx->id]) }}#bayar" aria-label="Bayar {{ $i->name }}">Bayar</a>@endif</div>
                <dl class="mt-2 grid grid-cols-3 gap-3 text-sm">@foreach (['Harga belanja' => $i->amount, 'Sudah dibayar' => $i->principal + $i->interest, 'Bunga' => $i->interest] as $k => $v)<div><dt class="text-soft">{{ $k }}</dt><dd class="num font-semibold tabular-nums">{{ money($v) }}</dd></div>@endforeach</dl></div>
        @empty<p class="text-soft">Belum ada belanja.</p>@endforelse</section>
    <section class="card lg:col-span-2"><h2 class="mb-1 font-semibold">Riwayat pembayaran</h2>
        @forelse ($payments as $p)
            <div class="flex flex-wrap items-center gap-3 border-t border-line py-2 first-of-type:border-t-0"><span class="min-w-0 flex-1"><span class="block font-semibold">{{ $p->date->translatedFormat('j M Y') }}</span><span class="block text-sm text-soft">{{ $p->transaction ? ($p->transaction->description ?: 'Belanja') : 'Seluruh tagihan' }}, dari {{ $p->fromAccount->name }}</span></span><span class="text-right"><span class="num block font-semibold tabular-nums">{{ money($p->principal + $p->interest) }}</span>@if ($p->interest > 0)<span class="block text-sm text-soft">bunga {{ money($p->interest) }}</span>@endif</span>@allowed('credit.unpay', $account)<x-delete small label="Hapus pembayaran" :action="route('credit.unpay', [$account->id, $p->id])" confirm="Hapus dan kembalikan saldo?" />@endallowed</div>
        @empty<p class="text-soft">Belum ada pembayaran. Transfer biasa ke rekening ini juga mengurangi tagihan.</p>@endforelse</section>
</div>
@endsection
