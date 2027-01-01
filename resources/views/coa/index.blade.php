@extends('layouts.app')
@section('title', 'Bagan akun')
@php
    use App\Services\Accounting\Coa;
    $groups = ['asset' => 'Aset', 'liability' => 'Liabilitas', 'equity' => 'Ekuitas', 'income' => 'Pendapatan', 'expense' => 'Beban'];
    $url = fn ($a) => match (true) {
        isset($a->account) => route('accounts.edit', $a->account),
        isset($a->category) => route('categories.edit', $a->category),
        isset($a->ledger) => route('ledger.edit', $a->ledger),
        default => route('coa.edit', $a->code),
    };
    $tree = [];
    foreach ($accounts as $a) {
        $tree[$a->parent ?? $a->code][] = $a;
    }
@endphp
@section('content')
<x-page title="Bagan akun">@allowed('opening')<a class="btn btn-quiet" href="{{ route('opening') }}">Isi saldo awal</a>@endallowed</x-page>
<details class="card mb-4"><summary class="flex min-h-11 items-center gap-3 font-semibold"><x-icon name="plus" size="18" class="text-accent-ink" /><span class="flex-1">Tambah akun</span><x-icon name="chevron-right" size="18" class="chev text-soft" /></summary>
    <div class="grid gap-2 pt-3 sm:grid-cols-2">@foreach ([['accounts.create', [], 'Rekening', 'Kas, bank, e-wallet, kartu kredit, dan paylater'], ['categories.create', ['type' => 'expense'], 'Beban', 'Akun pengeluaran, misalnya biaya sekolah'], ['categories.create', ['type' => 'income'], 'Pendapatan', 'Akun pemasukan, misalnya hasil usaha'], ['ledger.create', [], 'Aset, liabilitas, atau ekuitas lain', 'Misalnya uang muka, titipan, atau prive']] as [$r, $q, $t, $d])<a href="{{ route($r, $q) }}" class="rounded-xl border border-line px-4 py-3 hover:border-accent"><span class="block font-semibold">{{ $t }}</span><span class="block text-sm text-soft">{{ $d }}</span></a>@endforeach</div></details>
<div x-data="{ q: '' }">
    <label class="sr-only" for="q">Cari akun</label><input class="input mb-4" id="q" type="search" x-model="q" placeholder="Cari kode atau nama akun">
    @foreach ($groups as $type => $title)
        @php($all = array_filter($tree, fn ($g) => $g[0]->type === $type || ($type === 'equity' && $g[0]->type === 'oci')))
        @php($words = mb_strtolower(implode(' ', array_map(fn ($a) => "$a->code $a->name", array_merge(...array_values($all))))))
        <section class="card mb-4" x-show="@js($words).includes(q.trim().toLowerCase())"><h2 class="mb-1 font-semibold">{{ $title }}</h2><div class="divide-y divide-line">
            @foreach ($all as $head => $rows)
                @php($sum = array_sum(array_map(fn ($a) => $balances[$a->code] ?? 0, $rows)))
                <details class="py-1" x-data="{ s: @js(mb_strtolower(implode(' ', array_map(fn ($a) => "$a->code $a->name", $rows)))) }" x-show="s.includes(q.trim().toLowerCase())" :open="q.trim() !== ''">
                    <summary class="flex min-h-11 items-center gap-3"><span class="w-14 shrink-0 text-sm text-soft tabular-nums">{{ $head }}</span><span class="min-w-0 flex-1 font-semibold wrap-anywhere">{{ $rows[0]->name }}</span>@if ($sum)<span class="num text-sm tabular-nums">{{ money(($rows[0]->debit ? 1 : -1) * $sum / 100) }}</span>@endif<x-icon name="chevron-right" size="18" class="chev text-soft" /></summary>
                    <div class="pb-3">
                        @foreach (array_slice($rows, 1) as $a)
                            <a href="{{ $url($a) }}" class="-mx-2 flex min-h-11 items-center gap-3 rounded-xl px-2 hover:bg-raised" x-show="!q.trim() || @js(mb_strtolower("$a->code $a->name {$rows[0]->name} $head")).includes(q.trim().toLowerCase())"><span class="w-14 shrink-0 text-sm text-soft tabular-nums">{{ $a->code }}</span><span class="min-w-0 flex-1 wrap-anywhere">{{ $a->name }}</span>@if ($balances[$a->code] ?? 0)<span class="num text-sm text-soft tabular-nums">{{ money(($a->debit ? 1 : -1) * $balances[$a->code] / 100) }}</span>@endif<x-icon name="pencil" size="16" class="text-soft" /></a>
                        @endforeach
                        <div class="flex flex-wrap gap-2 pt-2"><a class="pick hover:border-accent" href="{{ $url($rows[0]) }}"><x-icon name="pencil" size="16" />Ubah atau hapus {{ $rows[0]->name }}</a>
                            @if (isset($rows[0]->category))@allowed('categories.create')<a class="pick hover:border-accent" href="{{ route('categories.create', ['type' => $type, 'parent_id' => $rows[0]->category]) }}"><x-icon name="plus" size="16" />Rincian</a>@endallowed
                            @elseif (in_array($head, Coa::ACCOUNT_GROUP))@allowed('accounts.create')<a class="pick hover:border-accent" href="{{ route('accounts.create', ['type' => array_search($head, Coa::ACCOUNT_GROUP)]) }}"><x-icon name="plus" size="16" />Rekening</a>@endallowed
                            @elseif (in_array($type, ['asset', 'liability', 'equity']) && $coa->canHaveChild($head))@allowed('ledger.create')<a class="pick hover:border-accent" href="{{ route('ledger.create', ['letak' => "p:$head"]) }}"><x-icon name="plus" size="16" />Rincian</a>@endallowed @endif
                            <a class="pick hover:border-accent" href="{{ route('reports.show', ['slug' => 'buku-besar', 'akun' => $head]) }}">Buku besar</a></div>
                    </div></details>
            @endforeach
        </div></section>
    @endforeach
</div>
@if ($removed)
    <details class="card"><summary class="flex min-h-11 items-center font-semibold">Akun bawaan yang dihapus ({{ count($removed) }})</summary><p class="hint">Akun ini muncul lagi sendiri bila Anda mencatat sesuatu yang memakainya.</p>
        @foreach ($removed as $a)@allowed('coa.restore')<form method="post" action="{{ route('coa.restore', $a->code) }}" class="flex items-center gap-3 border-t border-line py-2 first-of-type:mt-3">@csrf<span class="w-14 shrink-0 text-sm text-soft tabular-nums">{{ $a->code }}</span><span class="min-w-0 flex-1">{{ $a->name }}</span><button class="btn btn-quiet">Kembalikan</button></form>@endallowed @endforeach</details>
@endif
@endsection
