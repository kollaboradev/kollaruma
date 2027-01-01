@extends('layouts.app')
@section('title', $item->name)
@php($asset = $item->type === 'asset')
@section('content')
<x-page :title="$item->name" :back="route('coa.index')">@allowed('ledger.edit', $item)<a class="btn btn-quiet" href="{{ route('ledger.edit', $item->id) }}"><x-icon name="pencil" size="18" />Ubah</a>@endallowed</x-page>
<div class="grid grid-cols-1 items-start gap-4 lg:grid-cols-2">
    <section class="card"><p class="text-sm text-soft">Saldo</p><p class="num mt-1 text-3xl font-bold tabular-nums wrap-anywhere">{{ money($item->balance()) }}</p>
        <dl class="mt-5 grid grid-cols-2 gap-4">@foreach (['Kode akun' => $item->code, 'Kelompok laporan' => $item->section, 'Rincian dari' => $item->parent_code, 'Saldo awal' => money($item->opening_balance)] as $k => $v)@if ($v)<div><dt class="text-sm text-soft">{{ $k }}</dt><dd class="font-semibold">{{ $v }}</dd></div>@endif @endforeach</dl></section>
    @allowed('ledger.move', $item)<form method="post" action="{{ route('ledger.move', $item->id) }}" data-spend="{{ spend_spec([['amount']], ['type' => ['capital_out']]) }}" class="card flex flex-col gap-3">@csrf
        <h2 class="font-semibold">Catat mutasi</h2>
        <div><label class="label" for="type">Jenis mutasi</label><select class="input" id="type" name="type">@foreach (['capital_out' => 'Uang keluar dari rekening ('.($asset ? 'saldo bertambah' : 'saldo berkurang').')', 'capital_in' => 'Uang masuk ke rekening ('.($asset ? 'saldo berkurang' : 'saldo bertambah').')'] as $k => $l)<option value="{{ $k }}" @selected(old('type', $asset ? 'capital_out' : 'capital_in') === $k)>{{ $l }}</option>@endforeach</select></div>
        <div><label class="label" for="amount">Jumlah</label><x-money-input name="amount" :value="old('amount')" required /></div>
        <div><label class="label" for="acc">Rekening</label><select class="input" id="acc" name="account_id" required>@foreach ($accounts as $a)<option value="{{ $a->id }}" @selected(old('account_id') === $a->id)>{{ $a->name }}</option>@endforeach</select><p class="hint" data-left aria-live="polite"></p></div>
        <div><label class="label" for="date">Tanggal</label><input class="input" type="date" id="date" name="date" value="{{ old('date', today()->toDateString()) }}" max="{{ today()->toDateString() }}" required></div>
        <div><label class="label" for="description">Keterangan</label><input class="input" id="description" name="description" value="{{ old('description') }}" maxlength="190" placeholder="Boleh dikosongkan"></div>
        <p class="hint mt-0">Mutasi ini tidak masuk laba rugi.</p><button class="btn btn-primary">Simpan mutasi</button></form>@endallowed
    <section class="card lg:col-span-2"><h2 class="mb-3 font-semibold">Riwayat mutasi</h2>
        @forelse ($moves as $m)
            <div class="flex flex-wrap items-center gap-3 border-t border-line py-2 first-of-type:border-t-0"><span class="min-w-0 flex-1"><span class="block font-semibold">{{ $m->description }}</span><span class="block text-sm text-soft">{{ $m->date->translatedFormat('j M Y') }}, {{ $m->type === 'capital_out' ? 'keluar dari' : 'masuk ke' }} {{ $m->account->name }}</span></span><span class="num font-semibold tabular-nums">{{ money($m->amount) }}</span>@allowed('ledger.unmove', $item)<x-delete small label="Hapus mutasi" :action="route('ledger.unmove', [$item->id, $m->id])" confirm="Hapus dan kembalikan saldo?" />@endallowed</div>
        @empty<p class="text-soft">Belum ada mutasi.</p>@endforelse</section>
</div>
@endsection
