@props(['value'])
@php($tint = ['good' => 'mint', 'watch' => 'lemon', 'bad' => 'rose', 'info' => 'blue'][$value] ?? 'raised')
<span {{ $attributes->class('chip') }} style="background:var(--{{ $tint }});color:var(--on-{{ $tint }}, var(--soft))"><x-icon :name="['good' => 'circle-check', 'watch' => 'circle-alert', 'bad' => 'circle-alert'][$value] ?? 'ellipsis'" size="14" />{{ App\Services\Accounting\Analysis::STATUS[$value] }}</span>
