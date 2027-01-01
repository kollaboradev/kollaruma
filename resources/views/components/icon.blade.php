@props(['name', 'size' => 20])
@php($path = resource_path('icons/'.basename($name).'.svg'))
<span {{ $attributes->class('inline-flex shrink-0 [&>svg]:size-full') }} style="width:{{ $size }}px;height:{{ $size }}px" aria-hidden="true">{!! is_file($path) ? file_get_contents($path) : '' !!}</span>
