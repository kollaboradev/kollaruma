@props(['value', 'max', 'over' => false])
@php($pct = $max > 0 ? min(100, max(0, $value / $max * 100)) : 0)
<div {{ $attributes->class('bar') }} role="presentation"><i style="width:{{ round($pct, 1) }}%;background:var({{ $over ? '--bad' : '--accent' }})"></i></div>
