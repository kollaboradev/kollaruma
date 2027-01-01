@extends('layouts.plain')
@section('title', 'Kode verifikasi')
@section('content')
<div x-data="{ backup: {{ $errors->has('recovery_code') ? 'true' : 'false' }} }">
    <h1 class="text-3xl font-bold tracking-tight">Masukkan kode</h1>
    <p class="mt-2 mb-8 text-soft" x-text="backup ? 'Pakai salah satu kode cadangan yang Anda simpan.' : 'Buka aplikasi autentikator, lalu ketik 6 angka untuk kollaruma.'">Buka aplikasi autentikator, lalu ketik 6 angkanya.</p>
    <form method="post" action="{{ route('two-factor.login.store') }}" class="flex flex-col gap-4">@csrf
        <fieldset x-show="!backup" :disabled="backup"><x-field name="code" label="Kode 6 angka" inputmode="numeric" autocomplete="one-time-code" autofocus /></fieldset>
        <fieldset x-show="backup" x-cloak :disabled="!backup"><x-field name="recovery_code" label="Kode cadangan" autocomplete="off" /></fieldset>
        <button class="btn btn-primary text-base">Lanjut</button></form>
    <button type="button" class="mt-4 min-h-11 underline" @click="backup = !backup" x-text="backup ? 'Pakai kode 6 angka' : 'Tidak bisa membuka autentikator'"></button>
</div>
@endsection
