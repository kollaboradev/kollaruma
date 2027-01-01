{{-- Setengah lingkaran dari beberapa bagian. $parts: [[nilai, warna, keterangan], ...]. --}}
@props(['parts', 'label', 'max' => null])
@php
    $sum = max($max ?? array_sum(array_column($parts, 0)), 0.01);
    $gap = count(array_filter($parts, fn ($p) => $p[0] > 0)) > 1 ? 0.8 : 0;
    $at = 0;
@endphp
<div {{ $attributes->class('relative') }}>
    <svg viewBox="0 0 40 21" class="w-full" role="img" aria-label="{{ $label }}">
        <path d="M3.5 20a16.5 16.5 0 0 1 33 0" fill="none" stroke="var(--raised)" stroke-width="4.4" />
        @foreach ($parts as [$v, $color, $text])
            @continue($v <= 0)
            @php($len = min(100 - $at, $v / $sum * 100))
            <path d="M3.5 20a16.5 16.5 0 0 1 33 0" pathLength="100" fill="none" stroke="{{ $color }}" stroke-width="4.4" stroke-dasharray="{{ round(max(0.4, $len - $gap), 2) }} 200" stroke-dashoffset="{{ -round($at, 2) }}"><title>{{ $text }}</title></path>
            @php($at += $len)
        @endforeach
    </svg>
    <div class="absolute inset-x-0 bottom-0 flex flex-col items-center text-center leading-tight">{{ $slot }}</div>
</div>
