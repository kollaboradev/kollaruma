@extends('layouts.plain')
@section('title', 'Lupa kata sandi')
@section('content')
    <h1 class="text-3xl font-bold tracking-tight">Lupa kata sandi</h1>
    <p class="mt-2 mb-8 text-soft">Tautan untuk membuat kata sandi baru dikirim ke email Anda bila akunnya terdaftar.</p>
    <form method="post" action="{{ route('password.email') }}" class="flex flex-col gap-4">@csrf
        <x-field name="email" label="Email" type="email" :value="old('email')" autocomplete="username" autofocus />
        <button class="btn btn-primary text-base">Kirim tautan</button></form>
    <p class="mt-6"><a class="underline" href="{{ route('login') }}">Kembali ke halaman masuk</a></p>
@endsection
