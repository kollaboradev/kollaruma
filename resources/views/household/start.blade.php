@extends('layouts.plain')
@section('title', 'Mulai')
@php use App\Support\Labels; @endphp
@section('content')
    @if ($membership?->status === 'suspended')
        <h1 class="text-3xl font-bold tracking-tight">Akses Anda dinonaktifkan</h1>
        <p class="mt-2 text-soft">Pemilik keluarga menonaktifkan akses akun ini. Hubungi Pemilik untuk membukanya lagi.</p>
        <p class="mt-4"><a class="btn btn-quiet" href="{{ route('profile.export') }}">Ekspor data pribadi saya</a></p>
    @else
        @if ($membership)<div class="card mb-6"><p class="font-semibold">Anda sudah tidak menjadi anggota keluarga sebelumnya.</p><p class="mt-1 text-sm text-soft">Catatan pribadi Anda masih bisa diekspor.</p><a class="btn btn-quiet mt-3" href="{{ route('profile.export') }}">Ekspor data pribadi saya</a></div>@endif
        <h1 class="text-3xl font-bold tracking-tight">Buat keluarga</h1>
        <p class="mt-2 mb-8 text-soft">Anda menjadi Pemilik dan bisa mengundang pasangan atau anak setelahnya. Bila diundang keluarga lain, buka tautan di email undangannya.</p>
        <form method="post" action="{{ route('start.store') }}" class="flex flex-col gap-4">@csrf
            <x-field name="name" label="Nama keluarga" :value="old('name')" placeholder="Misalnya: Keluarga Melati" maxlength="120" autofocus />
            <fieldset><legend class="label">Anda di keluarga ini</legend><div class="flex flex-wrap gap-2">@foreach (Labels::RELATION as $k => $l)<label class="pick"><input type="radio" class="sr-only" name="relationship" value="{{ $k }}" required @checked(old('relationship') === $k)>{{ $l }}</label>@endforeach</div>@error('relationship')<p class="error">{{ $message }}</p>@enderror</fieldset>
            <button class="btn btn-primary text-base">Buat keluarga</button></form>
    @endif
@endsection
