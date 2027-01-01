{{-- Naik atau turun terhadap modal, selalu dengan kata supaya tidak bergantung pada warna. --}}
@props(['gain', 'cost' => 0])
@if (abs($gain) < 0.5)<span {{ $attributes->class('text-soft') }}>Tetap</span>@else<span {{ $attributes->class(['tabular-nums', 'text-good' => $gain > 0, 'text-bad' => $gain < 0]) }}>{{ $gain > 0 ? 'Naik' : 'Turun' }} {{ money(abs($gain)) }}{{ $cost > 0 ? ' ('.qty(abs($gain) / $cost * 100, 2).'%)' : '' }}</span>@endif
