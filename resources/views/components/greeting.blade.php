@php
    $me = App\Support\Tenant::member();
    $name = auth()->user()->greetingName();
@endphp
{{-- Nama dari profil akun yang login. Salam dan tanggal mengikuti jam perangkat, diisi sebelum halaman tampil. --}}
<div class="flex min-w-0 items-start gap-3 max-sm:w-full"><div class="min-w-0 flex-1"><p class="text-sm text-soft" data-today>{{ today()->translatedFormat('l, j F Y') }}</p>
    <h1 class="text-2xl font-bold tracking-tight wrap-anywhere"><span data-greet>Halo</span>{{ $name ? ', '.$name : '' }}</h1>
    <p class="text-sm text-soft">{{ $me->household->name }}, {{ $me->role->name }}</p>
    @unless ($name)<p class="mt-1 text-sm"><a class="underline" href="{{ route('profile') }}">Lengkapi nama Anda di profil</a></p>@endunless</div>
    <x-theme-toggle class="lg:hidden" /></div>
<script>
    (() => {
        const now = new Date(), h = now.getHours();
        document.querySelector('[data-greet]').textContent = h < 11 ? 'Selamat pagi' : h < 15 ? 'Selamat siang' : h < 19 ? 'Selamat sore' : 'Selamat malam';
        document.querySelector('[data-today]').textContent = now.toLocaleDateString('id-ID', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' });
    })();
</script>
