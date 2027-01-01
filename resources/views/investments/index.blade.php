@extends('layouts.app')
@section('title', 'Investasi')
@php
    use App\Support\Labels;
    $value = $investments->sum(fn ($i) => $i->value());
    $cost = $investments->sum(fn ($i) => $i->costBasis());
    $last = $investments->filter(fn ($i) => $i->isQuoted() && $i->auto_price)->max('priced_at');
@endphp
@section('content')
<x-page title="Investasi">@if ($investments->isNotEmpty())@allowed('investments.sell')<a class="btn btn-quiet" href="{{ route('investments.sell') }}">Jual</a>@endallowed @endif @allowed('investments.create')<a class="btn btn-primary" href="{{ route('investments.create') }}"><x-icon name="plus" size="18" /><span>Tambah<span class="max-sm:sr-only"> investasi</span></span></a>@endallowed</x-page>
@if ($investments->isEmpty() && $closed->isEmpty())
    <x-empty icon="trending-up" title="Belum ada investasi">Catat emas, saham, reksa dana, deposito, obligasi, kripto, atau penyertaan usaha untuk memantau naik turunnya.</x-empty>
@else
    <dl class="mb-4 grid grid-cols-2 gap-px overflow-hidden rounded-card border border-line bg-line sm:grid-cols-4">
        <div class="bg-card p-4"><dt class="text-sm text-soft">Nilai saat ini</dt><dd class="num font-semibold wrap-anywhere">{{ money($value) }}</dd></div>
        <div class="bg-card p-4"><dt class="text-sm text-soft">Modal</dt><dd class="num font-semibold wrap-anywhere">{{ money($cost) }}</dd></div>
        <div class="bg-card p-4"><dt class="text-sm text-soft">Belum dijual</dt><dd class="font-semibold wrap-anywhere"><x-change :gain="$value - $cost" :cost="$cost" /></dd></div>
        <div class="bg-card p-4"><dt class="text-sm text-soft">Hasil yang sudah diterima</dt><dd class="num font-semibold wrap-anywhere">{{ money($realized) }}</dd></div>
    </dl>
    <div class="mb-5 flex flex-wrap items-center justify-between gap-3"><p class="max-w-xl text-sm text-soft">Naik turun yang belum dijual tidak masuk laba rugi. Selisihnya baru dihitung sebagai untung atau rugi saat investasinya dijual.</p>
        @if (config('finance.prices.enabled'))@allowed('investments.refresh')<form method="post" action="{{ route('investments.refresh') }}" class="flex items-center gap-3">@csrf<button class="btn btn-quiet"><x-icon name="repeat" size="18" />Perbarui harga</button>@if ($last)<span class="text-sm text-soft">Harga per {{ $last->translatedFormat('j M Y') }}</span>@endif</form>@endallowed @endif</div>
    @foreach (Labels::INVESTMENT as $type => $label)
        @php($rows = $investments->where('type', $type))
        @continue($rows->isEmpty())
        <section class="mb-5"><div class="mb-2 flex items-baseline justify-between gap-3"><h2 class="font-semibold">{{ $label }}</h2><span class="num text-sm font-semibold tabular-nums">{{ money($rows->sum(fn ($i) => $i->value())) }}</span></div>
        <div class="card divide-y divide-line py-1!">@foreach ($rows as $i)
            <a href="{{ route('investments.show', $i->id) }}" class="-mx-2 flex items-start gap-3 px-2 py-3.5 hover:bg-raised"><span class="badge size-10 max-sm:hidden"><x-icon :name="Labels::INVESTMENT_ICON[$type]" /></span>
                <span class="min-w-0 flex-1"><span class="block font-semibold wrap-anywhere">{{ $i->name }}</span><span class="block text-sm text-soft">{{ $i->amountText() }}{{ $i->platform ? ', '.$i->platform : '' }}</span>
                    <span class="block text-sm text-soft">Modal {{ money($i->costBasis()) }}@if ($i->maturity_date), jatuh tempo {{ $i->maturity_date->translatedFormat('j M Y') }}@endif</span></span>
                <span class="text-right"><span class="num block font-semibold tabular-nums">{{ money($i->value()) }}</span>@unless (in_array($type, ['deposit', 'p2p']))<x-change class="block text-sm" :gain="$i->value() - $i->costBasis()" :cost="$i->costBasis()" />@endunless
                    @if ($i->isQuoted() && $i->auto_price && $i->priced_at?->lt(today()->subDays(5)))<span class="block text-sm text-bad">Harga lama, {{ $i->priced_at->translatedFormat('j M') }}</span>@endif</span></a>
        @endforeach</div></section>
    @endforeach
    @if ($closed->isNotEmpty())<details class="card mb-5"><summary class="font-semibold">Sudah dijual atau cair ({{ $closed->count() }})</summary><div class="mt-2 divide-y divide-line">@foreach ($closed as $i)<a href="{{ route('investments.show', $i->id) }}" class="flex justify-between gap-3 py-3"><span>{{ $i->name }}</span><span class="tabular-nums">{{ money($i->trades->sum('realized_gain')) }}</span></a>@endforeach</div></details>@endif
@endif
@if ($gold->isNotEmpty())
    <details class="card"><summary class="font-semibold">Harga emas per {{ $gold->flatten()->max('date')->translatedFormat('j F Y') }}</summary><p class="hint">Harga jual kembali adalah uang yang diterima bila emas dijual, dan dipakai sebagai nilai emas Anda. Sumber: Galeri 24 dan Pegadaian.</p>
        @foreach ($gold as $brand => $rows)<details class="mt-3 border-t border-line pt-3"><summary class="min-h-8">{{ Labels::GOLD[$brand][0] }}</summary><table class="table mt-2"><thead><tr><th>Berat</th><th class="r">Harga toko</th><th class="r">Jual kembali</th></tr></thead><tbody>@foreach ($rows as $q)<tr><td>{{ qty($q->weight, 4) }} gram</td><td class="r">{{ $q->store_price ? money($q->store_price) : '-' }}</td><td class="r">{{ money($q->price) }}</td></tr>@endforeach</tbody></table></details>@endforeach</details>
@endif
@endsection
