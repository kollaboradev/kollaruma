@extends('layouts.app')
@section('title', $debt->name)
@php
    use App\Support\Labels;
    $payable = $debt->direction === 'payable';
@endphp
@section('content')
<x-page :title="$debt->name" :back="route('debts.index')">@allowed('debts.edit', $debt)<a class="btn btn-quiet" href="{{ route('debts.edit', $debt->id) }}"><x-icon name="pencil" size="18" />Ubah</a>@endallowed</x-page>
<div class="grid grid-cols-1 gap-4 lg:grid-cols-3">
    <section class="card lg:col-span-2"><p class="text-sm text-soft">{{ $payable ? 'Sisa utang' : 'Sisa piutang' }}</p><p class="num mt-1 text-3xl font-bold wrap-anywhere">{{ money($debt->balance) }}</p>
        <x-bar class="mt-4" :value="$debt->initial_balance - $debt->balance" :max="$debt->initial_balance" /><p class="hint">Terbayar {{ money($debt->initial_balance - $debt->balance) }} dari {{ money($debt->initial_balance) }}</p>
        <dl class="mt-5 grid grid-cols-2 gap-4 sm:grid-cols-3">@foreach (array_filter(['Jenis' => Labels::DEBT[$debt->type], ($payable ? 'Pemberi pinjaman' : 'Peminjam') => $debt->counterparty, 'Bunga per tahun' => qty($debt->apr, 3).'%', 'Cicilan per bulan' => $debt->minimum_payment > 0 ? money($debt->minimum_payment) : null, 'Jatuh tempo' => $debt->due_day ? 'Tanggal '.$debt->due_day : null, 'Tujuan' => Labels::PURPOSE[$debt->purpose], 'Catatan' => $debt->note]) as $k => $v)<div><dt class="text-sm text-soft">{{ $k }}</dt><dd class="font-semibold wrap-anywhere">{{ $v }}</dd></div>@endforeach</dl></section>
    @if ($debt->balance > 0)
        @allowed('debts.pay', $debt)<form method="post" action="{{ route('debts.pay', $debt->id) }}" data-spend="{{ spend_spec($payable ? [['principal'], ['interest']] : []) }}" class="card flex flex-col gap-3">@csrf
            <h2 class="font-semibold">Catat pembayaran</h2>
            <div><label class="label" for="principal">Pokok</label><x-money-input name="principal" :value="old('principal', $debt->minimum_payment > $interest ? min($debt->balance, round($debt->minimum_payment - $interest)) : null)" /></div>
            <div><label class="label" for="interest">Bunga</label><x-money-input name="interest" :value="old('interest', $interest > 0 ? round($interest) : null)" /><p class="hint">Perkiraan dari sisa pokok. Sesuaikan dengan tagihan.</p></div>
            <div><label class="label" for="pacc">{{ $payable ? 'Bayar dari' : 'Masuk ke' }}</label><select class="input" id="pacc" name="account_id" required>@foreach ($accounts as $k => $n)<option value="{{ $k }}" @selected(old('account_id') === $k)>{{ $n }}</option>@endforeach</select><p class="hint" data-left aria-live="polite"></p></div>
            <div><label class="label" for="pdate">Tanggal</label><input class="input" type="date" id="pdate" name="date" value="{{ old('date', today()->toDateString()) }}" max="{{ today()->toDateString() }}" required></div>
            <button class="btn btn-primary">Simpan pembayaran</button></form>@endallowed
    @endif
    <section class="card lg:col-span-3"><h2 class="mb-3 font-semibold">Riwayat pembayaran</h2>
        @forelse ($debt->payments as $p)
            <div class="flex flex-wrap items-center gap-3 border-t border-line py-2 first-of-type:border-t-0"><span class="min-w-0 flex-1"><span class="block font-semibold">{{ $p->date->translatedFormat('j M Y') }}</span><span class="block text-sm text-soft">{{ $p->account->name }}</span></span><span class="text-right"><span class="num block font-semibold tabular-nums">{{ money($p->principal + $p->interest) }}</span>@if ($p->interest > 0)<span class="block text-sm text-soft">bunga {{ money($p->interest) }}</span>@endif</span>@allowed('debts.unpay', $debt)<x-delete small label="Hapus pembayaran" :action="route('debts.unpay', [$debt->id, $p->id])" confirm="Hapus dan kembalikan saldo?" />@endallowed</div>
        @empty
            <p class="text-soft">Belum ada pembayaran.</p>
        @endforelse</section>
</div>
@endsection
