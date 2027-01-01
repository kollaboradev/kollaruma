@props(['profile' => null, 'size' => 'size-9'])
@php($initial = mb_strtoupper(mb_substr(trim($profile?->nickname ?: ($profile?->full_name ?? '')), 0, 1)))
<span {{ $attributes->class("inline-flex $size shrink-0 items-center justify-center overflow-hidden rounded-full bg-raised font-display font-semibold text-soft") }} aria-hidden="true">@if ($profile?->avatar_url)<img src="{{ $profile->avatar_url }}" alt="" class="size-full object-cover">@elseif ($initial !== ''){{ $initial }}@else<x-icon name="user" size="18" />@endif</span>
