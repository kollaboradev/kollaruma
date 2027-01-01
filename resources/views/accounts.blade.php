@extends('layouts.app')
@section('title', 'Rekening')
@php use App\Support\Labels; @endphp
@section('content')
<x-page title="Rekening">@allowed('opening')<a class="btn btn-quiet" href="{{ route('opening') }}">Saldo awal</a>@endallowed @allowed('accounts.create')<a class="btn btn-primary" href="{{ route('accounts.create') }}"><x-icon name="plus" size="18" />Tambah rekening</a>@endallowed</x-page>
@foreach (Labels::ACCOUNT as $type => $label)
    @php($rows = $accounts->where('type', $type)->where('is_archived', false))
    @continue($rows->isEmpty())
    <section class="mb-6"><div class="mb-2 flex justify-between"><h2 class="font-semibold">{{ $label }}</h2><span class="num text-soft tabular-nums">{{ money($rows->sum('balance')) }}</span></div>
        <div class="card divide-y divide-line py-1!">
            @foreach ($rows as $a)
                <div class="flex items-center gap-3 py-3"><x-brand :account="$a" />
                    <a class="min-w-0 flex-1 hover:underline" href="{{ $type === 'credit' ? route('credit.show', $a->id) : route('transactions.index', ['account' => $a->id]) }}"><span class="block truncate font-semibold">{{ $a->name }}</span>@if ($a->institution)<span class="block truncate text-sm text-soft">{{ $a->institution }}</span>@endif<span class="num block text-sm font-semibold tabular-nums sm:hidden {{ $a->balance < 0 ? 'text-bad' : '' }}">{{ money($a->balance) }}</span></a>
                    <span class="num font-semibold tabular-nums max-sm:hidden {{ $a->balance < 0 ? 'text-bad' : '' }}">{{ money($a->balance) }}</span>
                    @if ($type === 'credit' && $a->balance < 0)<a class="btn btn-quiet px-3 text-sm" href="{{ route('credit.show', $a->id) }}" aria-label="Bayar tagihan {{ $a->name }}">Bayar</a>@endif
                    @allowed('accounts.edit', $a)<a class="icon-btn -mr-2" href="{{ route('accounts.edit', $a->id) }}" aria-label="Ubah {{ $a->name }}"><x-icon name="pencil" size="18" /></a>@endallowed</div>
            @endforeach
        </div></section>
@endforeach
@php($archived = $accounts->where('is_archived', true))
@if ($archived->isNotEmpty())
    <details class="card"><summary class="font-semibold">Diarsipkan ({{ $archived->count() }})</summary>@foreach ($archived as $a)@allowed('accounts.edit', $a)<a class="mt-3 flex min-h-11 items-center justify-between hover:underline" href="{{ route('accounts.edit', $a->id) }}"><span>{{ $a->name }}</span><span class="num tabular-nums">{{ money($a->balance) }}</span></a>@endallowed @endforeach</details>
@endif
@endsection
