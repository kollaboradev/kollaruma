{{-- $left: sisa tagihan bila dibayar dengan kartu kredit atau paylater. --}}
@props(['tx', 'left' => null])
@php
    use App\Support\Labels;
    $plus = in_array($tx->type, ['income', 'capital_in']);
    $url = match (true) {
        ! $tx->isDerived() => may('transactions.update', $tx) ? route('transactions.edit', $tx) : null,
        $tx->source_type === 'asset' => route('assets.show', $tx->source_id),
        $tx->source_type === 'debt' => route('debts.show', $tx->source_id),
        $tx->source_type === 'ledger_account' => route('ledger.show', $tx->source_id),
        $tx->source_type === 'credit_payment' => route('credit.show', $tx->to_account_id ?? $tx->source?->account_id),
        default => null,
    };
    $icon = $tx->category?->icon ?? ($tx->type === 'transfer' ? 'arrow-left-right' : 'layers');
    $title = $tx->description ?: ($tx->category?->name ?? Labels::TRANSACTION[$tx->type]);
    $undo = $tx->isPrivateTransfer() && $tx->created_by === auth()->id();
    // Nama pencatat hanya berguna bila lebih dari satu orang memakai pembukuan ini.
    $shared = $tx->private_to === null && book()->memberships->count() > 1;
    $meta = array_filter([
        $tx->type === 'transfer' ? $tx->account->name.' ke '.$tx->toAccount?->name : $tx->account->name,
        $tx->description ? $tx->category?->name : null,
        $tx->beneficiary?->name,
        $shared && $tx->creator ? 'dicatat '.$tx->creator->name : null,
    ]);
@endphp
<{{ $url ? 'a' : 'div' }} @if ($url) href="{{ $url }}" @endif class="flex items-center gap-3 py-3 {{ $url ? '-mx-2 rounded-xl px-2 hover:bg-raised' : '' }}">
    <span class="badge size-10"><x-icon :name="$icon" /></span>
    <span class="min-w-0 flex-1">
        <span class="block truncate font-semibold">{{ $title }}</span>
        <span class="block text-sm text-soft">{{ implode(', ', $meta) }}</span>
    </span>
    <span class="num text-right font-semibold whitespace-nowrap tabular-nums {{ $tx->type === 'income' ? 'text-good' : '' }}">{{ $plus ? '+' : '' }}{{ money($tx->amount) }}</span>
</{{ $url ? 'a' : 'div' }}>
@if ($undo)<div class="-mt-2 mb-2 pl-13"><x-delete :action="route('transactions.destroy', $tx)" label="Batalkan pemindahan" confirm="Kedua sisinya dihapus." /></div>@endif
@if ($left !== null)
    <div class="-mt-2 mb-2 flex items-center justify-between gap-3 pl-13"><span class="text-sm font-semibold {{ $left > 0 ? 'text-bad' : 'text-good' }}">{{ $left > 0 ? 'Belum dibayar '.money($left) : 'Tagihan lunas' }}</span>
        @if ($left > 0 && may('transactions.create'))<a class="btn btn-quiet px-4" href="{{ route('credit.show', [$tx->account_id, 'belanja' => $tx->id]) }}#bayar" aria-label="Bayar tagihan {{ $title }}">Bayar</a>@endif</div>
@endif
