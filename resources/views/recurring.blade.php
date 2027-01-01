@extends('layouts.app')
@section('title', 'Transaksi rutin')
@php use App\Support\Labels; @endphp
@section('content')
<x-page title="Transaksi rutin">@allowed('recurring.create')<a class="btn btn-primary" href="{{ route('recurring.create') }}"><x-icon name="plus" size="18" />Tambah jadwal</a>@endallowed</x-page>
@if ($items->isEmpty())
    <x-empty icon="repeat" title="Belum ada transaksi rutin">Jadwalkan gaji, listrik, internet, atau setoran tabungan. Aplikasi mencatatnya sendiri pada tanggalnya.</x-empty>
@else
    <div class="card divide-y divide-line py-1!">@foreach ($items as $r)
        <div class="flex items-center gap-2 py-3 {{ $r->is_active ? '' : 'text-soft' }}"><span class="badge mr-1 size-10"><x-icon :name="$r->category?->icon ?? 'arrow-left-right'" /></span>
            <span class="min-w-0 flex-1"><span class="block truncate font-semibold">{{ $r->description }}</span><span class="block text-sm text-soft">{{ Labels::FREQUENCY[$r->frequency] }}, {{ $r->isHeld() ? 'tertunda sejak '.$r->next_date->translatedFormat('j M Y').' karena saldo '.$r->account->name.' kurang' : ($r->is_active ? 'berikutnya '.$r->next_date->translatedFormat('j M Y') : 'dijeda') }}</span><span class="num block text-sm font-semibold tabular-nums">{{ $r->type === 'income' ? '+' : '' }}{{ money($r->amount) }}</span></span>
            @allowed('recurring.toggle', $r)<form method="post" action="{{ route('recurring.toggle', $r->id) }}">@csrf<button class="icon-btn" aria-label="{{ $r->is_active ? 'Jeda' : 'Lanjutkan' }} {{ $r->description }}"><x-icon :name="$r->is_active ? 'pause' : 'play'" size="18" /></button></form>@endallowed
            @allowed('recurring.edit', $r)<a class="icon-btn -mr-2" href="{{ route('recurring.edit', $r->id) }}" aria-label="Ubah {{ $r->description }}"><x-icon name="pencil" size="18" /></a>@endallowed</div>
    @endforeach</div>
@endif
@endsection
