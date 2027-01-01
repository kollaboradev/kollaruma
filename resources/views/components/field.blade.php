@props(['name', 'label', 'type' => 'text', 'value' => null, 'hint' => null, 'bag' => 'default', 'optional' => false, 'id' => null])
@php($e = $errors->getBag($bag)->first($name))
<div><label class="label" for="{{ $id ?? $name }}">{{ $label }}@if ($optional) <span class="font-normal text-soft">(opsional)</span>@endif</label>
    <input {{ $attributes->class('input') }} id="{{ $id ?? $name }}" name="{{ $name }}" type="{{ $type }}" value="{{ $type === 'password' ? '' : $value }}" @required(! $optional) @if ($e) aria-invalid="true" @endif>
    @if ($hint)<p class="hint">{{ $hint }}</p>@endif @if ($e)<p class="error" role="alert">{{ $e }}</p>@endif</div>
