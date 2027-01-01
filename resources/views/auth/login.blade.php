@extends('layouts.plain')
@section('title', 'Masuk')
@section('content')
    <img src="/icons/icon.svg" alt="" class="mb-6 size-14 rounded-2xl">
    <h1 class="text-3xl font-bold tracking-tight">Masuk ke {{ config('app.name') }}</h1>
    <p class="mt-2 mb-8 text-soft">{{ session('invitation') ? 'Masuk dengan email yang diundang untuk melanjutkan.' : 'Catat uang keluarga, aset, dan utang di satu tempat.' }}</p>
    <form method="post" action="{{ route('login') }}" class="flex flex-col gap-4">@csrf
        <x-field name="email" label="Email" type="email" :value="old('email')" autocomplete="username" autofocus />
        <x-field name="password" label="Kata sandi" type="password" autocomplete="current-password" />
        <div class="flex flex-wrap items-center justify-between gap-x-4"><label class="flex min-h-11 items-center gap-3"><input type="checkbox" name="remember" value="1" class="size-5 accent-accent">Tetap masuk</label><a class="inline-flex min-h-11 items-center underline" href="{{ route('password.request') }}">Lupa kata sandi</a></div>
        <button class="btn btn-primary text-base">Masuk</button>
    </form>
    @if (config('finance.allow_registration') || session('invitation'))<p class="mt-6 text-soft">Belum punya akun? <a class="font-semibold text-ink underline" href="{{ route('register') }}">Daftar</a></p>@endif
@endsection
