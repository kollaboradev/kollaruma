@extends('layouts.app')
@section('title', 'Izin '.$role->name)
@php
    use App\Support\Labels;
    $now = fn (string $key) => old('permission') !== null ? (old('permission')[$key] ?? '') : ($granted[$key] ?? '');
@endphp
@section('content')
<x-page :title="'Izin '.$role->name" :back="route('roles.index')">@if ($role->is_system)<form method="post" action="{{ route('roles.reset', $role->id) }}">@csrf<button class="btn btn-quiet">Kembalikan ke awal</button></form>@endif</x-page>
<p class="mb-4 text-soft">Izin yang tidak diberikan berarti ditolak. Perubahan langsung berlaku untuk semua orang dengan peran ini. Rekening pribadi orang dewasa tetap hanya terlihat oleh pemiliknya.</p>
<form method="post" action="{{ route('roles.update', $role->id) }}" class="flex flex-col gap-4">@csrf @method('put')
    @unless ($role->is_system)<div class="card"><x-field name="name" label="Nama peran" :value="old('name', $role->name)" maxlength="60" /></div>@endunless
    @foreach (Labels::RESOURCE as $r => $title)
        <fieldset class="card"><legend class="sr-only">{{ $title }}</legend><h2 class="mb-2 font-semibold" aria-hidden="true">{{ $title }}</h2>
            <div class="grid gap-x-8 sm:grid-cols-2">@foreach (Labels::ACTION as $a => $label)
                @php($k = "$r.$a")
                <div class="flex min-h-12 items-center gap-3" x-data="{ on: @js($now($k) !== ''), own: @js($now($k) === 'own') }">
                    <label class="flex min-h-11 flex-1 items-center gap-3"><input type="checkbox" class="size-5 accent-accent" x-model="on">{{ $label }}</label>
                    <input type="hidden" name="permission[{{ $k }}]" value="{{ $now($k) }}" :value="on ? (own ? 'own' : 'all') : ''">
                    @if ($a !== 'create')<label class="flex min-h-11 items-center gap-2 text-sm text-soft" x-show="on" x-cloak><input type="checkbox" class="size-4 accent-accent" x-model="own">Buatannya saja</label>@endif
                </div>
            @endforeach</div></fieldset>
    @endforeach
    <fieldset class="card"><legend class="sr-only">Izin lain</legend><h2 class="mb-2 font-semibold" aria-hidden="true">Izin lain</h2><div class="grid gap-x-8 sm:grid-cols-2">
        @foreach (Labels::PERMISSION as $k => $label)<label class="flex min-h-12 items-center gap-3"><input type="checkbox" class="size-5 accent-accent" name="permission[{{ $k }}]" value="all" @checked($now($k) !== '')>{{ $label }}</label>@endforeach</div></fieldset>
    <button class="btn btn-primary text-base sm:self-start">Simpan izin</button>
</form>
@unless ($role->is_system)<div class="mt-6"><x-delete :action="route('roles.destroy', $role->id)" label="Hapus peran" confirm="Hapus peran ini?" /></div>@endunless
@endsection
