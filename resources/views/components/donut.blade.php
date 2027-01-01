{{-- Cincin dari beberapa bagian. $parts: [[nilai, warna, keterangan], ...]. Celah kecil memisahkan tiap bagian. --}}
@props(['parts', 'label', 'max' => null, 'track' => 'var(--raised)', 'width' => 4])
@php
    $sum = max($max ?? array_sum(array_column($parts, 0)), 0.01);
    $gap = count(array_filter($parts, fn ($p) => $p[0] > 0)) > 1 ? 0.8 : 0;
    $at = 0;
@endphp
<div {{ $attributes->class('relative') }}>
    <svg viewBox="0 0 40 40" class="size-full -rotate-90" role="img" aria-label="{{ $label }}">
        <circle cx="20" cy="20" r="15.9155" fill="none" stroke="{{ $track }}" stroke-width="{{ $width }}" />
        @foreach ($parts as [$v, $color, $text])
            @continue($v <= 0)
            @php($len = min(100 - $at, $v / $sum * 100))
            <circle cx="20" cy="20" r="15.9155" fill="none" stroke="{{ $color }}" stroke-width="{{ $width }}" stroke-dasharray="{{ round(max(0.4, $len - $gap), 2) }} 100" stroke-dashoffset="{{ -round($at, 2) }}"><title>{{ $text }}</title></circle>
            @php($at += $len)
        @endforeach
    </svg>
    <div class="absolute inset-0 flex flex-col items-center justify-center text-center">{{ $slot }}</div>
</div>
