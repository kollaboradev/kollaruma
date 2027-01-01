@extends('layouts.plain')
@section('title', 'Konfirmasi kata sandi')
@section('content')
    <h1 class="text-3xl font-bold tracking-tight">Masukkan kata sandi lagi</h1>
    <p class="mt-2 mb-8 text-soft">Tindakan ini penting, jadi kami memastikan bahwa ini benar Anda.</p>
    <form method="post" action="{{ route('password.confirm.store') }}" class="flex flex-col gap-4">@csrf
        <x-field name="password" label="Kata sandi" type="password" autocomplete="current-password" autofocus />
        <button class="btn btn-primary text-base">Lanjut</button></form>
    <p class="mt-4"><a class="inline-flex min-h-11 items-center underline" href="{{ route('profile') }}">Batal</a></p>
@endsection
