@extends('layouts.app')
@section('title', 'Aset')
@php
    use App\Support\Labels;
    $own = $assets->whereNull('sold_at');
@endphp
@section('content')
<x-page title="Aset">@if ($own->isNotEmpty())@allowed('assets.sell.list')<a class="btn btn-quiet" href="{{ route('assets.sell.list') }}">Jual aset</a>@endallowed @endif @allowed('assets.create')<a class="btn btn-primary" href="{{ route('assets.create') }}"><x-icon name="plus" size="18" />Tambah aset</a>@endallowed</x-page>
@if ($assets->isEmpty())
    <x-empty icon="package" title="Belum ada aset">Tambahkan kendaraan, rumah, atau barang elektronik. Nilainya menyusut otomatis setiap bulan sesuai umur manfaat.</x-empty>
@else
    <dl class="mb-4 grid grid-cols-2 gap-px overflow-hidden rounded-card border border-line bg-line sm:grid-cols-3">
        <div class="bg-card p-4 max-sm:col-span-2"><dt class="text-sm text-soft">Nilai saat ini</dt><dd class="num text-xl font-bold wrap-anywhere">{{ money($own->sum('current_value')) }}</dd></div>
        <div class="bg-card p-4"><dt class="text-sm text-soft">Harga beli</dt><dd class="num font-semibold wrap-anywhere">{{ money($own->sum('cost')) }}</dd></div>
        <div class="bg-card p-4"><dt class="text-sm text-soft">Perubahan nilai</dt><dd class="num font-semibold wrap-anywhere">{{ money($own->sum('current_value') - $own->sum('cost')) }}</dd></div>
    </dl>
    <div class="card divide-y divide-line py-1!">
        @foreach ($assets as $a)
            <a href="{{ route('assets.show', $a->id) }}" class="-mx-2 flex items-center gap-3 px-2 py-3.5 hover:bg-raised"><span class="badge size-10"><x-icon :name="Labels::ASSET_ICON[$a->type]" /></span>
                <span class="min-w-0 flex-1"><span class="block truncate font-semibold">{{ $a->name }}</span><span class="block text-sm text-soft">{{ $a->sold_at ? 'Dijual '.$a->sold_at->translatedFormat('j M Y') : Labels::ASSET[$a->type].', beli '.$a->acquired_at->translatedFormat('M Y') }}</span></span>
                <span class="text-right"><span class="num block font-semibold tabular-nums">{{ money($a->sold_at ? $a->sold_price : $a->current_value) }}</span>@unless ($a->sold_at)<span class="block text-sm text-soft tabular-nums">{{ round($a->current_value / $a->cost * 100) }}% dari harga beli</span>@endunless</span></a>
        @endforeach
    </div>
@endif
@endsection
