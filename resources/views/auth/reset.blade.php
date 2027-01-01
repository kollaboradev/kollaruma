@extends('layouts.plain')
@section('title', 'Kata sandi baru')
@section('content')
    <h1 class="mb-8 text-3xl font-bold tracking-tight">Buat kata sandi baru</h1>
    <form method="post" action="{{ route('password.update') }}" class="flex flex-col gap-4">@csrf<input type="hidden" name="token" value="{{ request()->route('token') }}">
        <x-field name="email" label="Email" type="email" :value="old('email', request('email'))" autocomplete="username" />
        <x-field name="password" label="Kata sandi baru (minimal 8 karakter)" type="password" autocomplete="new-password" minlength="8" autofocus />
        <x-field name="password_confirmation" label="Ulangi kata sandi baru" type="password" autocomplete="new-password" minlength="8" />
        <button class="btn btn-primary text-base">Simpan kata sandi</button></form>
@endsection
