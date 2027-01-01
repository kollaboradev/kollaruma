@extends('layouts.app')
@section('title', 'Ubah transaksi')
@section('content')
<div class="mx-auto max-w-xl">
    <x-page title="Ubah transaksi" :back="route('transactions.index', ['month' => $tx->date->format('Y-m')])" />
    @if ($left !== null)
        <div class="card mb-4 flex items-center gap-3"><span class="badge size-10"><x-icon name="credit-card" /></span><p class="min-w-0 flex-1"><span class="block font-semibold">{{ $left > 0 ? 'Belum dibayar '.money($left) : 'Tagihan lunas' }}</span><span class="block text-sm text-soft">Memakai {{ $tx->account->name }}</span></p>@if ($left > 0)<a class="btn btn-primary" href="{{ route('credit.show', [$tx->account_id, 'belanja' => $tx->id]) }}#bayar">Bayar</a>@endif</div>
    @endif
    <div class="card">@include('partials.transaction-form', ['tx' => $tx])</div>
    <div class="mt-6"><x-delete :action="route('transactions.destroy', $tx)" confirm="Hapus transaksi ini?" /></div>
</div>
@endsection
