@props(['name', 'value' => null, 'id' => null, 'big' => false, 'symbol' => true, 'placeholder' => '0'])
<div x-data="money(@js($value === null ? null : (string) $value))" class="relative">
    @if ($symbol)
        <span class="pointer-events-none absolute inset-y-0 left-3.5 flex items-center font-display text-soft {{ $big ? 'text-xl' : '' }}">{{ config('finance.symbol') }}</span>
    @endif
    <input type="text" inputmode="decimal" autocomplete="off" id="{{ $id ?? $name }}" :value="text" @input="type($event)" placeholder="{{ $placeholder }}"
        {{ $attributes->class(['input num', 'pl-11' => $symbol && ! $big, 'min-h-16 pl-14 text-3xl font-semibold' => $big]) }}
        @error($name) aria-invalid="true" @enderror>
    <input type="hidden" name="{{ $name }}" :value="raw">
</div>
