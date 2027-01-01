@extends('layouts.app')
@section('title', 'Utang & piutang')
@php
    use App\Support\Labels;
    $duration = fn (?int $m) => $m === null ? 'Tidak lunas dalam 50 tahun' : ($m >= 12 ? intdiv($m, 12).' tahun ' : '').($m % 12 ? ($m % 12).' bulan' : '');
    $names = ['minimum' => ['Bayar minimum', 'Setiap utang dibayar sesuai cicilannya saja.'], 'snowball' => ['Snowball', 'Dahulukan sisa utang terkecil supaya cepat ada yang lunas.'], 'avalanche' => ['Avalanche', 'Dahulukan bunga tertinggi supaya total bunga paling hemat.']];
@endphp
@section('content')
<x-page title="Utang & piutang">@allowed('debts.create')<a class="btn btn-primary" href="{{ route('debts.create') }}"><x-icon name="plus" size="18" />Tambah catatan</a>@endallowed</x-page>
@if ($payable->isEmpty() && $receivable->isEmpty())
    <x-empty icon="hand-coins" title="Belum ada utang atau piutang">Catat KPR, cicilan, pinjaman, atau uang yang dipinjam orang lain. Setiap pembayaran langsung memotong saldo rekening.</x-empty>
@endif
@foreach ([['Utang saya', $payable], ['Piutang', $receivable]] as [$title, $rows])
    @continue($rows->isEmpty())
    <section class="mb-6"><div class="mb-2 flex justify-between"><h2 class="font-semibold">{{ $title }}</h2><span class="num text-soft tabular-nums">{{ money($rows->sum('balance')) }}</span></div>
        <div class="card divide-y divide-line py-1!">@foreach ($rows as $d)
            <a href="{{ route('debts.show', $d->id) }}" class="-mx-2 block px-2 py-3.5 hover:bg-raised"><span class="flex justify-between gap-3"><span class="min-w-0"><span class="block truncate font-semibold">{{ $d->name }}</span><span class="block text-sm text-soft">{{ Labels::DEBT[$d->type] }}{{ $d->apr > 0 ? ', bunga '.qty($d->apr, 3).'% per tahun' : ', tanpa bunga' }}</span></span><span class="text-right"><span class="num block font-semibold tabular-nums">{{ $d->balance > 0 ? money($d->balance) : 'Lunas' }}</span><span class="block text-sm text-soft">dari {{ money($d->initial_balance) }}</span></span></span><x-bar class="mt-2.5" :value="$d->initial_balance - $d->balance" :max="$d->initial_balance" /></a>
        @endforeach</div></section>
@endforeach
@if ($plans)
    <section aria-labelledby="plan"><h2 id="plan" class="text-lg font-semibold">Simulasi pelunasan</h2><p class="mt-1 mb-3 text-soft">Isi tambahan pembayaran per bulan untuk melihat strategi mana yang lebih cepat dan hemat.</p>
        <form class="mb-4 flex max-w-md items-end gap-2"><div class="flex-1"><label class="label" for="extra">Tambahan per bulan</label><x-money-input name="extra" :value="$extra ?: null" /></div><button class="btn btn-quiet min-h-12">Hitung</button></form>
        <div class="grid gap-4 md:grid-cols-3">@foreach ($plans as $k => $p)
            <div class="card"><h3 class="font-semibold">{{ $names[$k][0] }}</h3><p class="mt-1 text-sm text-soft">{{ $names[$k][1] }}</p>
                <p class="num mt-4 text-xl font-bold">{{ $duration($p['months']) }}</p>
                @if ($p['months'] !== null)<p class="text-sm text-soft">Total bunga {{ money($p['interest']) }}</p>@else<p class="text-sm text-bad">Pembayarannya belum menutup bunga. Naikkan cicilan atau tambahan per bulan.</p>@endif
                @if ($p['order'])<ol class="mt-3 flex flex-col gap-1 border-t border-line pt-3 text-sm">@foreach ($p['order'] as $n => $mo)<li class="flex justify-between gap-2"><span class="truncate">{{ $n }}</span><span class="whitespace-nowrap text-soft">bulan ke-{{ $mo }}</span></li>@endforeach</ol>@endif</div>
        @endforeach</div>
        <p class="hint">Simulasi memakai bunga tetap. Bunga kartu kredit dan paylater dihitung harian, pinjaman lain bulanan.</p></section>
@endif
@endsection
