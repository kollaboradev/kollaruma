@extends('layouts.app')
@section('title', $goal->name)
@php
    $rest = max(0, $goal->target_amount - $saved);
    $monthsLeft = $goal->target_date && $goal->target_date->gt(today()) ? max(1, (int) ceil(today()->floatDiffInMonths($goal->target_date))) : null;
@endphp
@section('content')
<x-page :title="$goal->name" :back="route('goals.index')">@allowed('goals.edit', $goal)<a class="btn btn-quiet" href="{{ route('goals.edit', $goal->id) }}"><x-icon name="pencil" size="18" />Ubah</a>@endallowed</x-page>
<div class="grid grid-cols-1 gap-4 lg:grid-cols-3">
    <section class="card lg:col-span-2"><p class="text-sm text-soft">Terkumpul</p><p class="num mt-1 text-3xl font-bold wrap-anywhere">{{ money($saved) }}</p><x-bar class="mt-4" :value="$saved" :max="$goal->target_amount" /><p class="hint">{{ $rest > 0 ? 'Kurang '.money($rest).' dari '.money($goal->target_amount) : 'Target tercapai' }}@if ($rest > 0 && $monthsLeft). Sisihkan sekitar {{ money(ceil($rest / $monthsLeft)) }} per bulan sampai {{ $goal->target_date->translatedFormat('F Y') }}.@endif</p></section>
    @allowed('goals.entry', $goal)<form method="post" action="{{ route('goals.entry', $goal->id) }}" class="card flex flex-col gap-3">@csrf
        <div class="grid grid-cols-2 gap-2"><label class="pick justify-center"><input class="sr-only" type="radio" name="kind" value="add" @checked(old('kind', 'add') === 'add')>Tambah</label><label class="pick justify-center"><input class="sr-only" type="radio" name="kind" value="withdraw" @checked(old('kind') === 'withdraw')>Pakai</label></div>
        <div><label class="label" for="amount">Jumlah</label><x-money-input name="amount" :value="old('amount')" /></div>
        <div><label class="label" for="gdate">Tanggal</label><input class="input" type="date" id="gdate" name="date" value="{{ old('date', today()->toDateString()) }}" max="{{ today()->toDateString() }}" required></div>
        <div><label class="label" for="note">Disimpan di atau catatan</label><input class="input" id="note" name="note" value="{{ old('note') }}" maxlength="190"></div>
        <button class="btn btn-primary">Simpan alokasi</button><p class="text-sm text-soft">Alokasi hanya menandai uang untuk target ini. Saldo rekening tidak berubah.</p></form>@endallowed
    <section class="card lg:col-span-3"><h2 class="mb-3 font-semibold">Riwayat alokasi</h2>@forelse ($goal->entries as $e)<div class="flex flex-wrap items-center gap-3 border-t border-line py-2 first-of-type:border-t-0"><span class="min-w-0 flex-1"><span class="block font-semibold">{{ $e->date->translatedFormat('j M Y') }}</span>@if ($e->note)<span class="block text-sm text-soft">{{ $e->note }}</span>@endif</span><span class="num font-semibold tabular-nums">{{ $e->amount > 0 ? '+' : '' }}{{ money($e->amount) }}</span>@allowed('goals.unentry', $goal)<x-delete small label="Hapus alokasi" :action="route('goals.unentry', [$goal->id, $e->id])" confirm="Hapus alokasi ini?" />@endallowed</div>@empty<p class="text-soft">Belum ada alokasi.</p>@endforelse</section>
</div>
@endsection
