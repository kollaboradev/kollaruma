@props(['title', 'back' => null])
<header class="mb-5 flex flex-wrap items-center gap-2">
    @if ($back)
        <a href="{{ $back }}" class="icon-btn -ml-3" aria-label="Kembali"><x-icon name="chevron-left" size="24" /></a>
    @endif
    <h1 class="mr-auto min-w-0 text-2xl font-bold tracking-tight wrap-break-word">{{ $title }}</h1>
    {{ $slot }}
</header>
