<!DOCTYPE html>
<html lang="id" data-theme="light">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <title>@hasSection('title')@yield('title') · @endif{{ config('app.name') }}</title>
    <meta name="theme-color" content="#fafcff">
    <meta name="robots" content="noindex">
    <meta name="mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-title" content="{{ config('app.name') }}">
    <link rel="manifest" href="/manifest.webmanifest">
    <link rel="icon" href="/icons/icon.svg" type="image/svg+xml">
    <link rel="apple-touch-icon" href="/icons/apple-touch-icon.png">
    <script>
        (() => {
            // Ganti akun di perangkat yang sama: buang semua yang disimpan pengguna sebelumnya, kecuali pilihan mode warna.
            const who = @js(auth()->id());
            if (localStorage.getItem('owner') !== who) {
                const theme = localStorage.getItem('theme');
                localStorage.clear();
                sessionStorage.clear();
                if (theme) localStorage.setItem('theme', theme);
                if (who) localStorage.setItem('owner', who);
            }
            const t = localStorage.getItem('theme') === 'dark' ? 'dark' : 'light';
            document.documentElement.dataset.theme = t;
            document.querySelector('meta[name=theme-color]').content = t === 'dark' ? '#081022' : '#fafcff';
        })();
    </script>
    @vite(['resources/css/app.css', 'resources/js/app.js'])
</head>
<body class="min-h-dvh">
@yield('body')
</body>
</html>
