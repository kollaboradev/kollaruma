@extends('layouts.plain')
@section('title', 'Verifikasi email')
@section('content')
    <h1 class="text-3xl font-bold tracking-tight">Periksa email Anda</h1>
    <p class="mt-2 mb-6 text-soft">Kami mengirim tautan verifikasi ke <span class="font-semibold text-ink wrap-anywhere">{{ auth()->user()->email }}</span>. Buka tautannya untuk melanjutkan.</p>
    <form method="post" action="{{ route('verification.send') }}">@csrf<button class="btn btn-primary w-full text-base">Kirim ulang tautan</button></form>
    <p class="mt-4"><a class="inline-flex min-h-11 items-center underline" href="{{ route('profile.email') }}">Alamatnya salah, ganti email</a></p>
@endsection
