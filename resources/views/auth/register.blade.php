@extends('layouts.plain')
@section('title', 'Daftar')
@php($child = session('invitation_child'))
@section('content')
    <h1 class="text-3xl font-bold tracking-tight">Buat akun</h1>
    <p class="mt-2 mb-8 text-soft">{{ $child ? 'Cukup nama panggilan dan email yang diundang orang tua.' : (session('invitation') ? 'Pakai email yang diundang supaya undangannya bisa diterima.' : 'Setelah email diverifikasi, Anda membuat keluarga dan bisa mengundang anggota lain.') }}</p>
    <form method="post" action="{{ route('register') }}" class="flex flex-col gap-4">@csrf
        @if ($child)
            <x-field name="nickname" label="Nama panggilan" :value="old('nickname')" maxlength="40" autocomplete="nickname" autofocus />
        @else
            <x-field name="name" label="Nama lengkap" :value="old('name')" autocomplete="name" autofocus />
            <x-field name="nickname" label="Nama panggilan" :value="old('nickname')" maxlength="40" autocomplete="nickname" hint="Dipakai untuk menyapa Anda." optional />
        @endif
        <x-field name="email" label="Email" type="email" :value="old('email')" autocomplete="username" />
        <x-field name="password" label="Kata sandi (minimal 8 karakter)" type="password" autocomplete="new-password" minlength="8" />
        <x-field name="password_confirmation" label="Ulangi kata sandi" type="password" autocomplete="new-password" minlength="8" />
        <button class="btn btn-primary text-base">Daftar</button>
    </form>
    <p class="mt-6 text-soft">Sudah punya akun? <a class="font-semibold text-ink underline" href="{{ route('login') }}">Masuk</a></p>
@endsection
