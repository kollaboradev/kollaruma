@extends('layouts.base')
{{-- Halaman tanpa menu: masuk, daftar, undangan, dan akun yang belum punya keluarga. --}}
@section('body')
<main class="mx-auto flex min-h-dvh {{ $wide ?? false ? 'max-w-3xl' : 'max-w-sm justify-center' }} flex-col px-5 py-10" style="padding-top:max(2.5rem,env(safe-area-inset-top))">
    <x-theme-toggle class="absolute top-[max(1rem,env(safe-area-inset-top))] right-4" />
    @if ($wide ?? false)<p class="mb-6 flex items-center gap-3 font-display font-bold"><img src="/icons/icon.svg" alt="" class="size-9 rounded-xl">{{ config('app.name') }}</p>@endif
    @if (session('status'))<p role="status" class="mb-5 flex items-center gap-2 rounded-xl border border-line bg-card px-4 py-3"><x-icon name="circle-check" class="text-good" />{{ App\Support\Labels::STATUS[session('status')] ?? session('status') }}</p>@endif
    @yield('content')
    @auth
        <div class="mt-8 flex flex-wrap items-center gap-x-4 gap-y-2 border-t border-line pt-4 text-sm text-soft"><span class="min-w-0 flex-1 truncate">Masuk sebagai {{ auth()->user()->email }}</span>
            @unless (request()->routeIs('profile*'))<a class="underline" href="{{ route('profile') }}">Profil saya</a>@else<a class="underline" href="{{ route('start') }}">Kembali</a>@endunless
            <form method="post" action="{{ route('logout') }}">@csrf<button class="min-h-11 underline">Keluar</button></form></div>
    @endauth
</main>
@endsection
