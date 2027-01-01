@extends('layouts.plain')
@section('title', 'Undangan')
@section('content')
    <h1 class="text-3xl font-bold tracking-tight">Undangan ke {{ $invitation->household }}</h1>
    @if ($invitation->state !== 'open')
        <p class="mt-3 text-soft">{{ match ($invitation->state) { 'used' => 'Undangan ini sudah dipakai.', 'expired' => 'Undangan ini sudah kedaluwarsa. Minta undangan baru ke pengirimnya.', default => 'Undangan ini sudah dibatalkan.' } }}</p>
        <a class="btn btn-quiet mt-6" href="/">Ke beranda</a>
    @else
        <p class="mt-3 text-soft">Anda diundang sebagai <strong class="text-ink">{{ $invitation->role_name }}</strong>. {{ App\Support\Labels::ROLE_HINT[$invitation->role_key] ?? '' }}</p>
        @error('invitation')<p class="error mt-4" role="alert">{{ $message }}</p>@enderror
        @guest
            <div class="mt-8 flex flex-col gap-3"><a class="btn btn-primary text-base" href="{{ route('register') }}">Buat akun</a><a class="btn btn-quiet text-base" href="{{ route('login') }}">Saya sudah punya akun</a></div>
        @else
            @if (! $match)
                <p class="card mt-6">Undangan ini untuk alamat email lain. Keluar, lalu masuk dengan email yang diundang.</p>
            @elseif (! auth()->user()->hasVerifiedEmail())
                <p class="mt-6"><a class="btn btn-primary" href="{{ route('verification.notice') }}">Verifikasi email dahulu</a></p>
            @elseif ($busy)
                <p class="card mt-6">Akun Anda masih terdaftar di keluarga lain, dan satu akun hanya bisa aktif di satu keluarga. Bila ingin pindah, keluar dari keluarga itu lewat halaman Anggota keluarga, lalu buka tautan ini lagi. Datanya tidak digabung otomatis.</p>
            @else
                <form method="post" action="{{ route('invitation.accept', $token) }}" class="mt-6 flex flex-col gap-4">@csrf
                    @if ($invitation->role_key === 'child')<label class="card flex items-start gap-3"><input type="checkbox" name="aware" value="1" class="mt-0.5 size-5 accent-accent" required><span>Saya mengerti bahwa orang tua bisa melihat uang saku, transaksi, dan target saya.</span></label>@error('aware')<p class="error">{{ $message }}</p>@enderror @endif
                    <button class="btn btn-primary text-base">Bergabung</button></form>
            @endif
        @endguest
    @endif
@endsection
