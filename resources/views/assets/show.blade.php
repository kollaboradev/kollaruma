@extends('layouts.app')
@section('title', $asset->name)
@php
    use App\Support\Labels;
    $recorded = $asset->depreciations->count();
    $next = $schedule[$recorded] ?? null;
@endphp
@section('content')
<x-page :title="$asset->name" :back="route('assets.index')">
    @unless ($asset->sold_at)@allowed('assets.edit', $asset)<a class="btn btn-quiet" href="{{ route('assets.edit', $asset->id) }}"><x-icon name="pencil" size="18" />Ubah</a>@endallowed @endunless
</x-page>
<div class="grid grid-cols-1 gap-4 lg:grid-cols-3">
    <section class="card lg:col-span-2">
        <p class="text-sm text-soft">{{ $asset->sold_at ? 'Nilai buku saat dijual' : 'Nilai saat ini' }}</p>
        <p class="num mt-1 text-3xl font-bold wrap-anywhere">{{ money($asset->current_value) }}</p>
        @if ($asset->sold_at)
            @php($gain = $asset->sold_price - $asset->current_value)
            <p class="mt-2">Dijual {{ $asset->sold_at->translatedFormat('j F Y') }} seharga {{ money($asset->sold_price) }}, {{ $gain >= 0 ? 'untung' : 'rugi' }} {{ money(abs($gain)) }} dari nilai buku.</p>
        @endif
        <dl class="mt-5 grid grid-cols-2 gap-4 sm:grid-cols-3">
            @foreach (array_filter(['Harga beli' => money($asset->cost), 'Tanggal perolehan' => $asset->acquired_at->translatedFormat('j M Y'), 'Metode' => Labels::METHOD[$asset->method],
                'Umur manfaat' => $schedule ? $asset->useful_life_months.' bulan' : null, 'Nilai sisa' => $schedule ? money($asset->salvage_value) : null, 'Akumulasi penyusutan' => $schedule ? money($asset->cost - $asset->current_value) : null, 'Catatan' => $asset->note]) as $k => $v)
                <div><dt class="text-sm text-soft">{{ $k }}</dt><dd class="font-semibold wrap-anywhere">{{ $v }}</dd></div>
            @endforeach
        </dl>
        @if ($schedule)
            <x-bar class="mt-5" :value="$recorded" :max="count($schedule)" />
            <p class="hint">{{ $recorded }} dari {{ count($schedule) }} bulan sudah disusutkan.@if ($next && ! $asset->sold_at) Berikutnya {{ $next['date']->translatedFormat('j M Y') }} sebesar {{ money($next['amount']) }}.@endif</p>
        @endif
    </section>
    <div class="flex flex-col gap-4">
        @if ($asset->method === 'none' && ! $asset->sold_at)
            @allowed('assets.value', $asset)<form method="post" action="{{ route('assets.value', $asset->id) }}" class="card flex flex-col gap-3">@csrf
                <h2 class="font-semibold">Perbarui nilai</h2>
                <div><label class="label" for="value">Perkiraan nilai pasar</label><x-money-input name="value" /></div>
                <div><label class="label" for="vdate">Per tanggal</label><input class="input" type="date" id="vdate" name="date" value="{{ today()->toDateString() }}" required></div>
                <button class="btn btn-primary">Simpan nilai</button></form>@endallowed
        @endif
        @unless ($asset->sold_at)
            <details class="card" id="jual" @if (request('jual') || $errors->any()) open @endif><summary class="font-semibold">Jual aset ini</summary>
                @allowed('assets.sell', $asset)<form method="post" action="{{ route('assets.sell', $asset->id) }}" class="mt-4 flex flex-col gap-3">@csrf
                    <div><label class="label" for="sold_price">Harga jual</label><x-money-input name="sold_price" /><p class="hint">Nilai buku sekarang {{ money($asset->current_value) }}. Selisihnya masuk laba rugi sebagai untung atau rugi penjualan.</p></div>
                    <div><label class="label" for="sold_at">Tanggal jual</label><input class="input" type="date" id="sold_at" name="sold_at" value="{{ today()->toDateString() }}" required></div>
                    <div><label class="label" for="acc">Uang masuk ke</label><select class="input" id="acc" name="account_id"><option value="">Tidak mengubah saldo</option>@foreach ($accounts as $k => $n)<option value="{{ $k }}">{{ $n }}</option>@endforeach</select></div>
                    <button class="btn btn-quiet">Catat penjualan</button></form>@endallowed</details>
        @endunless
    </div>
    @if ($schedule)
        <section class="card lg:col-span-3"><h2 class="mb-3 font-semibold">Jadwal penyusutan</h2><div class="max-h-96 overflow-auto"><table class="table"><thead><tr><th>Tanggal</th><th class="r">Penyusutan</th><th class="r">Nilai buku</th></tr></thead><tbody>
            @foreach ($schedule as $r)<tr class="{{ $r['sequence'] > $recorded ? 'text-soft' : '' }}"><td>{{ $r['date']->translatedFormat('j M Y') }}</td><td class="r">{{ money($r['amount']) }}</td><td class="r">{{ money($r['book_value']) }}</td></tr>@endforeach
        </tbody></table></div><p class="hint">Baris redup belum jatuh tempo.</p></section>
    @elseif ($asset->valuations->isNotEmpty())
        <section class="card lg:col-span-3"><h2 class="mb-3 font-semibold">Riwayat nilai</h2><table class="table"><tbody>@foreach ($asset->valuations as $r)<tr><td>{{ $r->date->translatedFormat('j M Y') }}</td><td class="r">{{ money($r->value) }}</td></tr>@endforeach</tbody></table></section>
    @endif
</div>
@if ($asset->sold_at)<div class="mt-6">@allowed('assets.destroy', $asset)<x-delete :action="route('assets.destroy', $asset->id)" confirm="Hapus aset beserta transaksinya?" />@endallowed</div>@endif
@endsection
