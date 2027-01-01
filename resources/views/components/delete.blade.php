@props(['action', 'confirm', 'label' => 'Hapus', 'small' => false])
{{-- Konfirmasi dua langkah tanpa dialog bawaan peramban. --}}
<form method="post" action="{{ $action }}" x-data="{ ask: false }" class="inline-flex flex-wrap items-center gap-2">
    @csrf @method('delete')
    @if ($small)
        <button type="button" class="icon-btn" x-show="!ask" @click="ask = true" aria-label="{{ $label }}"><x-icon name="trash-2" size="18" /></button>
    @else
        <button type="button" class="btn btn-danger" x-show="!ask" @click="ask = true"><x-icon name="trash-2" size="18" />{{ $label }}</button>
    @endif
    <span x-show="ask" x-cloak class="text-sm">{{ $confirm }}</span>
    <button class="btn btn-danger" x-show="ask" x-cloak>Ya, hapus</button>
    <button type="button" class="btn btn-quiet" x-show="ask" x-cloak @click="ask = false">Batal</button>
</form>
