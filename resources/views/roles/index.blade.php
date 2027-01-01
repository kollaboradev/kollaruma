@extends('layouts.app')
@section('title', 'Peran dan izin')
@php use App\Support\Labels; @endphp
@section('content')
<x-page title="Peran dan izin" :back="route('family')" />
<div class="card divide-y divide-line py-1!">
    @foreach ($roles as $r)
        <{{ $r->isOwner() ? 'div' : 'a' }} @unless ($r->isOwner()) href="{{ route('roles.edit', $r->id) }}" @endunless class="-mx-2 flex items-center gap-3 px-2 py-3.5 {{ $r->isOwner() ? '' : 'hover:bg-raised' }}"><span class="badge size-10"><x-icon name="shield" /></span>
            <span class="min-w-0 flex-1"><span class="block font-semibold">{{ $r->name }}</span><span class="block text-sm text-soft">{{ Labels::ROLE_HINT[$r->key] ?? 'Peran buatan sendiri, '.$r->permissions->count().' izin.' }}</span></span>
            <span class="text-right text-sm text-soft">{{ $r->members_count }} orang</span>@unless ($r->isOwner())<x-icon name="chevron-right" size="18" class="text-soft" />@endunless</{{ $r->isOwner() ? 'div' : 'a' }}>
    @endforeach
</div>
<form method="post" action="{{ route('roles.store') }}" class="card mt-4 grid items-end gap-4 sm:grid-cols-3">@csrf
    <h2 class="font-semibold sm:col-span-3">Buat peran baru</h2>
    <x-field name="name" label="Nama peran" :value="old('name')" maxlength="60" placeholder="Misalnya: Bendahara" />
    <div><label class="label" for="from">Izin awal disalin dari</label><select class="input" id="from" name="from"><option value="">Kosong</option>@foreach ($roles->reject->isOwner() as $r)<option value="{{ $r->id }}" @selected(old('from') === $r->id)>{{ $r->name }}</option>@endforeach</select></div>
    <button class="btn btn-primary min-h-12">Buat peran</button>
</form>
@endsection
