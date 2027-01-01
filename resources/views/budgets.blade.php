@extends('layouts.app')
@section('title', 'Anggaran')
@php
    $m = \Illuminate\Support\Carbon::createFromFormat('!Y-m', $month);
    $budget = $rows->sum('budget');
    $spent = $rows->where('budget', '>', 0)->sum('spent');
@endphp
@section('content')
<x-page title="Anggaran"><form method="post" action="{{ route('budgets.copy') }}">@csrf<input type="hidden" name="month" value="{{ $month }}"><button class="btn btn-quiet"><x-icon name="copy" size="18" />Salin bulan lalu</button></form></x-page>
<div class="mb-4 flex items-center justify-between">
    <a class="icon-btn" href="{{ route('budgets.index', ['month' => $m->copy()->subMonth()->format('Y-m')]) }}" aria-label="Bulan sebelumnya"><x-icon name="chevron-left" /></a>
    <h2 class="text-lg font-semibold">{{ $m->translatedFormat('F Y') }}</h2>
    <a class="icon-btn" href="{{ route('budgets.index', ['month' => $m->copy()->addMonth()->format('Y-m')]) }}" aria-label="Bulan berikutnya"><x-icon name="chevron-right" /></a>
</div>
@php($planned = $income->sum('budget'))
<section class="card mb-4"><p class="text-sm text-soft">Terpakai dari kategori yang dianggarkan</p><p class="num mt-1 mb-3 text-2xl font-bold wrap-anywhere">{{ money($spent) }} <span class="text-base font-normal text-soft">dari {{ money($budget) }}</span></p><x-bar :value="$spent" :max="$budget" :over="$spent > $budget" />
    @if ($planned)<p class="mt-4">{{ $planned >= $budget ? 'Bisa ditabung atau diinvestasikan' : 'Anggaran melebihi pemasukan sebesar' }} <strong class="num {{ $planned >= $budget ? 'text-good' : 'text-bad' }}">{{ money(abs($planned - $budget)) }}</strong>@if ($planned >= $budget), yaitu {{ round(($planned - $budget) / $planned * 100) }}% dari perkiraan pemasukan @endif</p>@else<p class="hint">Isi perkiraan pemasukan di bawah untuk melihat sisa yang bisa ditabung.</p>@endif</section>
<form method="post" action="{{ route('budgets.update') }}">
    @csrf @method('put')<input type="hidden" name="month" value="{{ $month }}">
    @foreach ([['Pengeluaran', $rows, true], ['Perkiraan pemasukan', $income, false]] as [$title, $list, $out])
    <h2 class="mt-6 mb-2 font-semibold first-of-type:mt-0">{{ $title }}</h2>
    <div class="card divide-y divide-line py-1!">
        @foreach ($list as $r)
            @php($id = $r->category->id)
            <div class="grid grid-cols-[1fr_10rem] items-center gap-x-3 gap-y-2 py-3 sm:grid-cols-[1fr_12rem]">
                <label for="b{{ $id }}" class="flex min-w-0 items-center gap-3"><span class="badge size-10"><x-icon :name="$r->category->icon" /></span><span class="min-w-0"><span class="block font-semibold">{{ $r->category->name }}</span><span class="block text-sm {{ $out && $r->budget && $r->spent > $r->budget ? 'font-semibold text-bad' : 'text-soft' }}">{{ $out && $r->budget && $r->spent > $r->budget ? 'Lewat '.money($r->spent - $r->budget) : ($out ? 'Terpakai ' : 'Diterima ').money($r->spent) }}</span></span></label>
                <x-money-input :name="'budget['.$id.']'" :id="'b'.$id" :value="$r->budget ?: null" />
                @if ($r->budget)<x-bar class="col-span-2" :value="$r->spent" :max="$r->budget" :over="$out && $r->spent > $r->budget" />@endif
            </div>
        @endforeach
    </div>
    @endforeach
    <button class="btn btn-primary mt-4 w-full text-base sm:w-auto">Simpan anggaran</button>
</form>
@endsection
