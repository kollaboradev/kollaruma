@extends('layouts.app')
@section('title', 'Ubah akun')
@php($credit = $group === 'credit')
@section('content')
<div class="mx-auto max-w-xl"><x-page title="Ubah akun" :back="route('coa.index')" />
    <form method="post" action="{{ route('coa.update', $account->code) }}" class="card flex flex-col gap-5">@csrf @method('put')
        <div><p class="text-sm text-soft">Kode akun</p><p class="font-semibold tabular-nums">{{ $account->code }}</p><p class="hint">Kode akun bawaan tetap karena diisi otomatis oleh aplikasi.</p></div>
        <div><label class="label" for="name">Nama akun</label><input class="input" id="name" name="name" value="{{ old('name', $account->name) }}" maxlength="80"><p class="hint">Kosongkan untuk kembali ke nama bawaan, {{ $original }}.</p></div>
        <fieldset class="flex flex-col gap-4 border-t border-line pt-5"><legend class="sr-only">Saldo awal</legend>
            <div><h2 class="font-semibold">Saldo awal</h2>
                <p class="hint">@if (in_array($account->type, ['income', 'expense']))Akun pendapatan dan beban selalu mulai dari nol, jadi tidak punya saldo awal.
                    @elseif ($account->code === App\Services\Accounting\Coa::CAPITAL)Dihitung otomatis dari semua saldo awal: aset dikurangi utang. <a class="underline" href="{{ route('opening') }}">Ubah saldo awal</a>
                    @elseif ($group && $accounts->isEmpty())Belum ada rekening di akun ini. Isi saldonya, rekening pertama dibuat otomatis.
                    @elseif ($group)Saldo {{ $credit ? 'tagihan yang belum dibayar' : 'tiap rekening' }} sebelum mulai mencatat.
                    @elseif ($add)Berasal dari data yang dimiliki sebelum mulai mencatat. Buka datanya untuk mengubah nilainya.
                    @else Diisi otomatis oleh aplikasi.@endif</p></div>
            @foreach ($accounts as $a)
                <div><label class="label" for="acc-{{ $a->id }}">{{ $a->name }}</label><x-money-input name="accounts[{{ $a->id }}]" id="acc-{{ $a->id }}" :value="old('accounts.'.$a->id, $credit ? 0.0 - (float) $a->opening_balance : (float) $a->opening_balance)" />@error("accounts.$a->id")<p class="error">{{ $message }}</p>@enderror</div>
            @endforeach
            @if ($group && $accounts->isEmpty())<div><label class="label" for="new">{{ $account->name }}</label><x-money-input name="new" :value="old('new', 0)" /></div>@endif
            @foreach ($ledger as $a)
                <div><label class="label" for="led-{{ $a->id }}">{{ $a->code }} {{ $a->name }}</label><x-money-input name="ledger[{{ $a->id }}]" id="led-{{ $a->id }}" :value="old('ledger.'.$a->id, (float) $a->opening_balance)" /></div>
            @endforeach
            @if ($items->isNotEmpty())
                <ul>@foreach ($items as $i)<li class="border-t border-line first:border-t-0"><a href="{{ $i->url }}" class="flex min-h-12 items-center gap-3 hover:underline"><span class="min-w-0 flex-1 wrap-anywhere">{{ $i->name }}</span><span class="num font-semibold tabular-nums">{{ money($i->value) }}</span><x-icon name="pencil" size="16" class="text-soft" /></a></li>@endforeach</ul>
            @endif
            @php($n = $accounts->count() + $ledger->count() + $items->count())
            @if ($n > 1)<p class="flex justify-between gap-3 border-t border-line pt-3 font-semibold"><span>Jumlah tersimpan</span><span class="num tabular-nums">{{ money(($credit ? -1 : 1) * $accounts->sum('opening_balance') + $ledger->sum('opening_balance') + $items->sum('value')) }}</span></p>@endif
            @if ($add)<a class="btn btn-quiet self-start" href="{{ $add[0] }}"><x-icon name="plus" size="18" />{{ $add[1] }}</a>@endif
        </fieldset>
        <button class="btn btn-primary text-base">Simpan</button></form>
    <section class="card mt-4" aria-labelledby="del"><h2 id="del" class="font-semibold">Hapus akun</h2>
        @if ($locked)<p class="hint">{{ $locked }}</p>
        @else<p class="hint">Akun bawaan yang dihapus bisa dikembalikan dari halaman Bagan akun.</p><div class="mt-3"><x-delete :action="route('coa.destroy', $account->code)" confirm="Hapus akun ini dari bagan?" /></div>@endif</section></div>
@endsection
