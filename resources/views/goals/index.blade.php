@extends('layouts.app')
@section('title', 'Target & dana darurat')
@php($emergency = $goals->firstWhere('type', 'emergency'))
@section('content')
<x-page title="Target & dana darurat">@allowed('goals.create')<a class="btn btn-primary" href="{{ route('goals.create') }}"><x-icon name="plus" size="18" />Tambah target</a>@endallowed</x-page>
<p class="mb-4 text-soft">Nama target, jumlah, dan tenggat Anda isi sendiri. Terkumpul adalah jumlah setoran yang Anda catat di target itu, dan saldo rekening tidak berubah. Ketuk target untuk menyetor.</p>
<dl class="mb-4 grid grid-cols-2 gap-px overflow-hidden rounded-card border border-line bg-line sm:grid-cols-3">
    <div class="bg-card p-4"><dt class="text-sm text-soft">Saldo rekening</dt><dd class="num font-semibold wrap-anywhere">{{ money($liquid) }}</dd></div>
    <div class="bg-card p-4"><dt class="text-sm text-soft">Dialokasikan ke target</dt><dd class="num font-semibold wrap-anywhere">{{ money($allocated) }}</dd></div>
    <div class="bg-card p-4 max-sm:col-span-2"><dt class="text-sm text-soft">Bebas dipakai</dt><dd class="num font-semibold wrap-anywhere {{ $liquid < $allocated ? 'text-bad' : '' }}">{{ money($liquid - $allocated) }}</dd></div>
</dl>
<div class="mb-6 grid gap-4 md:grid-cols-2">
    @foreach ($goals as $g)
        @php($saved = (float) $g->entries_sum_amount)
        <a href="{{ route('goals.show', $g->id) }}" class="card block hover:bg-raised"><span class="flex items-center gap-3"><span class="badge size-10"><x-icon :name="$g->type === 'emergency' ? 'shield' : 'target'" /></span><span class="min-w-0 flex-1"><span class="block truncate font-semibold">{{ $g->name }}</span><span class="block text-sm text-soft">{{ $g->target_date ? 'Target '.$g->target_date->translatedFormat('F Y') : 'Tanpa tenggat' }}</span></span><span class="num font-semibold">{{ floor(min(100, $saved / $g->target_amount * 100)) }}%</span></span><x-bar class="my-3" :value="$saved" :max="$g->target_amount" /><span class="text-sm"><span class="num font-semibold">{{ money($saved) }}</span> <span class="text-soft">dari {{ money($g->target_amount) }}</span></span></a>
    @endforeach
</div>
@unless (App\Support\Tenant::isChild())
<section class="card" aria-labelledby="calc"><h2 id="calc" class="text-lg font-semibold">Kalkulator dana darurat</h2>
    <form class="mt-4 grid items-end gap-4 sm:grid-cols-3">
        <div><label class="label" for="expense">Pengeluaran pokok per bulan</label><x-money-input name="expense" :value="$expense ?: null" /></div>
        <div><label class="label" for="stability">Penghasilan</label><select class="input" id="stability" name="stability">@foreach (['stable' => 'Tetap (karyawan tetap, ASN)', 'moderate' => 'Cukup stabil (kontrak, usaha mapan)', 'unstable' => 'Tidak tetap (lepas, usaha baru)'] as $k => $l)<option value="{{ $k }}" @selected($k === $stability)>{{ $l }}</option>@endforeach</select></div>
        <div><label class="label" for="dependants">Jumlah tanggungan</label><input class="input" type="number" inputmode="numeric" min="0" max="20" id="dependants" name="dependants" value="{{ $dependants }}"></div>
        <button class="btn btn-quiet">Hitung</button>
    </form>
    <p class="mt-5 text-soft">Disarankan {{ $months }} bulan pengeluaran:</p><p class="num text-2xl font-bold">{{ money($expense * $months) }}</p>
    @if (! $emergency && $expense > 0)@allowed('goals.create')<a class="btn btn-primary mt-4" href="{{ route('goals.create', ['type' => 'emergency', 'target' => $expense * $months]) }}">Jadikan target</a>@endallowed @endif
    <p class="hint">Isian awal memakai rata-rata pengeluaran 3 bulan terakhir. Jumlah bulan mengikuti patokan umum 3 sampai 12 bulan.</p></section>
@endunless
@endsection
