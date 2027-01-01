{{-- Penanda rekening: logo yang dipasang pengguna, atau huruf dengan warna bank atau penyedianya. --}}
@props(['account', 'size' => 'size-10'])
@php($b = App\Support\Brands::of($account))
@if ($account->logo)<span {{ $attributes->class("brand brand-logo $size") }} aria-hidden="true"><img src="{{ $account->logo }}" alt=""></span>
@else<span {{ $attributes->class("brand $size") }} style="--brand:{{ $b->color }};--brand-ink:{{ $b->ink }}" aria-hidden="true">@if ($b->mark){{ $b->mark }}@else<x-icon :name="App\Support\Labels::ACCOUNT_ICON[$account->type]" size="18" />@endif</span>@endif
