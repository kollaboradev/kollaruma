{{-- Satu prioritas dari Advisor. compact: ringkas untuk beranda. --}}
@props(['item', 'n', 'compact' => false, 'story' => null])
@php($tint = $item['step'] <= 2 ? 'rose' : ($item['step'] <= 5 ? 'lemon' : 'mint'))
@if ($compact)
<li><a href="{{ route('analysis') }}#prioritas" class="flex items-start gap-3 rounded-xl py-3 hover:underline"><span class="inline-flex size-10 shrink-0 items-center justify-center rounded-xl" style="background:var(--{{ $tint }});color:var(--on-{{ $tint }})"><x-icon :name="$item['icon']" /></span><span class="min-w-0 flex-1"><span class="block text-xs font-semibold text-soft">{{ $item['label'] }}</span><span class="block font-semibold wrap-anywhere">{{ $item['title'] }}</span><span class="mt-0.5 block text-sm text-soft">{{ $item['money'] }}, {{ mb_strtolower(mb_substr($item['when'], 0, 1)).mb_substr($item['when'], 1) }}</span></span></a></li>
@else
<li class="card flex flex-col">
    <div class="flex items-start gap-3"><span class="inline-flex size-11 shrink-0 items-center justify-center rounded-xl" style="background:var(--{{ $tint }});color:var(--on-{{ $tint }})"><x-icon :name="$item['icon']" /></span><div class="min-w-0"><p class="text-xs font-semibold text-soft">{{ $n }}. {{ $item['label'] }}</p><h3 class="font-semibold wrap-anywhere">{{ $item['title'] }}</h3></div></div>
    <p class="mt-3 wrap-anywhere">{{ $item['text'] }}</p>
    <p class="mt-2 text-sm text-soft wrap-anywhere">{{ $item['reason'] }}</p>
    <p class="mt-2 text-sm wrap-anywhere" data-story="{{ $n }}" @if (! $story) hidden @endif>{{ $story }}</p>
    @if ($item['tip'])<p class="mt-3 rounded-xl bg-raised p-3 text-sm">{{ $item['tip'] }}</p>@endif
    <div class="mt-auto pt-4"><dl class="grid grid-cols-2 gap-x-4 gap-y-3 border-t border-line pt-3 text-sm">
        <div><dt class="text-soft">Nominal</dt><dd class="num font-semibold wrap-anywhere">{{ $item['money'] }}</dd></div>
        <div><dt class="text-soft">Kesulitan</dt><dd class="font-semibold">{{ $item['difficulty'] }}</dd></div>
        <div class="col-span-2"><dt class="text-soft">Tenggat</dt><dd class="font-semibold">{{ $item['when'] }}</dd></div>
        <div class="col-span-2"><dt class="text-soft">Perkiraan dampak</dt><dd class="font-semibold">@forelse ($item['impact'] as $x)<span class="flex justify-between gap-3"><span class="font-normal">{{ $x['name'] }}</span><span class="num whitespace-nowrap">{{ $x['from'] }} jadi {{ $x['to'] }}</span></span>@empty{{ $item['effect'] ?? 'Tidak mengubah rasio secara langsung' }}@endforelse</dd></div>
    </dl></div>
    <a href="{{ route(['budgets' => 'budgets.index', 'debts' => 'debts.index', 'goals' => 'goals.index', 'investments' => 'investments.index', 'transactions' => 'transactions.index'][$item['go']] ?? $item['go']) }}" class="btn btn-quiet mt-4">Buka {{ ['budgets' => 'anggaran', 'debts' => 'utang', 'goals' => 'target', 'investments' => 'investasi', 'transactions' => 'transaksi'][$item['go']] ?? 'data analisa' }}</a>
</li>
@endif
