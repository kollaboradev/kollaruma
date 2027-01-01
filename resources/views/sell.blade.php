@extends('layouts.app')
@section('title', $title)
@section('content')
<div class="mx-auto max-w-xl"><x-page :title="$title" :back="route($back.'.index')" />
@if ($items->isEmpty())
    <x-empty icon="package" title="Belum ada yang bisa dijual">Tambahkan dulu lewat menu <a class="underline" href="{{ route($back.'.create') }}">{{ $back === 'assets' ? 'Tambah aset' : 'Tambah investasi' }}</a>.</x-empty>
@else
    <p class="mb-3 text-soft">Pilih yang mau dijual.</p>
    <div class="card divide-y divide-line py-1!">@foreach ($items as $i)
        <a href="{{ $i->url }}" class="-mx-2 flex items-center gap-3 px-2 py-3.5 hover:bg-raised"><span class="badge size-10"><x-icon :name="$i->icon" /></span><span class="min-w-0 flex-1"><span class="block font-semibold wrap-anywhere">{{ $i->name }}</span><span class="block text-sm text-soft">{{ $i->detail }}</span></span><span class="num font-semibold tabular-nums">{{ money($i->value) }}</span><x-icon name="chevron-right" size="18" class="text-soft" /></a>
    @endforeach</div>
@endif</div>
@endsection
