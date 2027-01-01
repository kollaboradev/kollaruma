@extends('layouts.base')
@php
    use App\Support\Access;
    use App\Support\Tenant;
    $nav = [
        ['dashboard', 'Beranda', 'layout-dashboard', 'dashboard'],
        ['transactions.index', 'Transaksi', 'arrow-left-right', 'transactions.*'],
        ['accounts.index', 'Rekening', 'wallet', ['accounts.*', 'credit.*']],
        ['budgets.index', 'Anggaran', 'chart-pie', 'budgets.*'],
        ['assets.index', 'Aset', 'package', 'assets.*'],
        ['investments.index', 'Investasi', 'trending-up', 'investments.*'],
        ['debts.index', 'Utang & piutang', 'hand-coins', 'debts.*'],
        ['goals.index', 'Target & dana darurat', 'target', 'goals.*'],
        ['recurring.index', 'Transaksi rutin', 'repeat', 'recurring.*'],
        ['analysis', 'Analisa keuangan', 'heart-pulse', 'analysis'],
        ['reports', 'Laporan', 'receipt', 'reports*'],
        ['coa.index', 'Akun & saldo awal', 'book-open', ['coa.*', 'ledger.*', 'opening']],
        ['categories.index', 'Kategori & peruntukan', 'tags', ['categories.*', 'beneficiaries.*']],
        ['family', 'Anggota keluarga', 'users', ['family*', 'members.*']],
        ['roles.index', 'Peran dan izin', 'shield', 'roles.*'],
        ['activity', 'Riwayat aktivitas', 'calendar-clock', 'activity'],
        ['profile', 'Profil saya', 'user', 'profile*'],
    ];
    // Menu mengikuti izin. Akun anak hanya memakai empat halaman.
    $child = Tenant::isChild();
    $nav = array_values(array_filter($nav, fn ($n) => $child ? in_array($n[0], ['dashboard', 'transactions.index', 'accounts.index', 'goals.index', 'profile']) : ($n[0] === 'profile' || Access::allows(Access::forRoute($n[0])))));
    $menu = collect($nav)->keyBy(0);
    $me = Tenant::member();
    $books = Tenant::books();
    $writes = Tenant::may('transactions.create');
    $sheetFailed = $errors->any() && old('_form') === 'sheet';
@endphp
@section('body')
<div x-data="{ menu: false }" @if (request()->routeIs('dashboard', 'transactions.index', 'accounts.index')) data-live @endif @keydown.escape.window="menu = false; $store.sheet.open = false">
    {{-- Navigasi samping: tetap di komputer, laci di ponsel --}}
    <div x-show="menu" x-cloak x-transition.opacity @click="menu = false" class="fixed inset-0 z-30 bg-black/60 lg:hidden"></div>
    <aside class="fixed inset-y-0 left-0 z-40 flex w-68 flex-col gap-1 overflow-y-auto border-r border-line bg-card p-4 transition-transform max-lg:invisible max-lg:-translate-x-full"
        :class="menu && 'max-lg:visible! max-lg:translate-x-0!'" style="padding-top:max(1rem,env(safe-area-inset-top))">
        <a href="{{ route('dashboard') }}" class="mb-4 flex items-center gap-3 px-2 font-display text-lg font-bold tracking-tight">
            <img src="/icons/icon.svg" alt="" class="size-9 rounded-xl">{{ config('app.name') }}
        </a>
        @if ($writes)<button type="button" class="btn btn-primary mb-3 max-lg:hidden" @click="$store.sheet.open = true"><x-icon name="plus" />Catat transaksi</button>@endif
        <nav aria-label="Menu utama" class="flex flex-col gap-0.5 pb-2">
            @foreach ($nav as [$route, $label, $icon, $match])
                @php($on = request()->routeIs($match))
                <a href="{{ route($route) }}" @if ($on) aria-current="page" @endif class="flex min-h-11 items-center gap-3 rounded-xl px-3 {{ $on ? 'bg-raised font-semibold text-ink' : 'text-soft hover:bg-raised hover:text-ink' }}">
                    <x-icon :name="$icon" class="{{ $on ? 'text-accent-ink' : '' }}" />{{ $label }}
                </a>
            @endforeach
        </nav>
        <div class="mt-auto flex items-center gap-1 border-t border-line pt-3">
            <a href="{{ route('profile') }}" class="flex min-w-0 flex-1 items-center gap-2 rounded-xl px-2 py-1.5 text-sm hover:bg-raised"><x-avatar :profile="auth()->user()->profile" /><span class="min-w-0"><span class="block truncate font-semibold">{{ auth()->user()->greetingName() ?? 'Profil saya' }}</span><span class="block truncate text-xs text-soft">{{ $me->household->name }}, {{ $me->role->name }}</span></span></a>
            <button type="button" class="icon-btn" x-data="themeToggle" @click="toggle" :aria-label="theme === 'dark' ? 'Pakai mode terang' : 'Pakai mode gelap'">
                <span x-show="theme === 'dark'"><x-icon name="sun" /></span><span x-show="theme !== 'dark'" x-cloak><x-icon name="moon" /></span>
            </button>
            <form method="post" action="{{ route('logout') }}">@csrf<button class="icon-btn" aria-label="Keluar"><x-icon name="log-out" /></button></form>
        </div>
    </aside>

    <main class="mx-auto max-w-5xl px-4 pb-32 lg:ml-68 lg:px-8 lg:pb-12 min-[81.25rem]:mx-auto min-[81.25rem]:translate-x-34" style="padding-top:max(1.25rem,env(safe-area-inset-top))">
        @if (session('status'))
            <p role="status" x-data="{ show: true }" x-init="setTimeout(() => show = false, {{ session('pay') ? 12000 : 4000 }})" x-show="show" x-transition.opacity class="mb-4 flex items-center gap-2 rounded-xl border border-line bg-card px-4 py-3"><x-icon name="circle-check" class="text-good" />{{ App\Support\Labels::STATUS[session('status')] ?? session('status') }}@if (session('pay'))<a class="ml-auto font-semibold underline" href="{{ session('pay') }}">Bayar sekarang</a>@endif</p>
        @endif
        @if ($errors->any() && ! $sheetFailed)
            <div role="alert" class="mb-4 flex items-start gap-2 rounded-xl border border-bad bg-card px-4 py-3 text-bad"><x-icon name="circle-alert" /><ul>@foreach ($errors->all() as $e)<li>{{ $e }}</li>@endforeach</ul></div>
        @endif
        @if ($me->household->delete_at)
            <div role="alert" class="mb-4 flex flex-wrap items-center gap-x-3 gap-y-1 rounded-xl border border-bad bg-card px-4 py-3"><x-icon name="circle-alert" class="text-bad" /><span class="min-w-0 flex-1">Keluarga ini akan dihapus pada {{ $me->household->delete_at->translatedFormat('j F Y') }}. <a class="underline" href="{{ route('profile.export') }}">Ekspor data</a> sebelum tanggal itu.</span>@allowed('family.keep')<form method="post" action="{{ route('family.keep') }}">@csrf<button class="btn btn-quiet">Batalkan penghapusan</button></form>@endallowed</div>
        @endif
        @if (count($books) > 1)
            @if (request()->routeIs(...App\Http\Controllers\HouseholdController::PAGES))
                <form method="post" action="{{ route('book') }}" class="mb-4 flex gap-1 overflow-x-auto rounded-xl bg-raised p-1 sm:w-fit" role="group" aria-label="Pembukuan">@csrf<input type="hidden" name="to" value="{{ request()->route()->getName() }}">
                    @foreach ($books as $k => $n)<button name="book" value="{{ $k }}" @if (Tenant::scope() === (string) $k) aria-pressed="true" @endif class="min-h-11 flex-1 rounded-lg px-4 text-sm font-semibold whitespace-nowrap {{ Tenant::scope() === (string) $k ? 'bg-card text-ink' : 'text-soft hover:text-ink' }}">{{ $n }}</button>@endforeach
                </form>
            @elseif (! Tenant::isFamily() && ! request()->routeIs('profile*', 'family*', 'members.*', 'roles.*', 'activity'))
                <p class="mb-3 text-sm text-soft">Pembukuan {{ $books[Tenant::scope()] ?? 'Pribadi' }}</p>
            @endif
        @endif
        @yield('content')
    </main>

    {{-- Navigasi bawah untuk ponsel --}}
    <nav aria-label="Menu cepat" class="fixed inset-x-0 bottom-0 z-20 grid auto-cols-fr grid-flow-col border-t border-line bg-card lg:hidden" style="padding-bottom:env(safe-area-inset-bottom)">
        @foreach ([$menu['dashboard'], $menu['transactions.index'] ?? false, $writes ? null : false, $menu['accounts.index'] ?? false] as $item)
            @continue($item === false)
            @if ($item)
                @php($on = request()->routeIs($item[3]))
                <a href="{{ route($item[0]) }}" @if ($on) aria-current="page" @endif class="flex min-h-16 flex-col items-center justify-center gap-1 text-xs {{ $on ? 'font-semibold text-ink' : 'text-soft' }}"><x-icon :name="$item[2]" size="22" class="{{ $on ? 'text-accent-ink' : '' }}" />{{ $item[1] }}</a>
            @else
                <span class="flex items-center justify-center"><button type="button" @click="$store.sheet.open = true" aria-label="Catat transaksi" class="flex size-14 -translate-y-4 items-center justify-center rounded-full bg-accent text-on-accent ring-6 ring-page"><x-icon name="plus" size="28" /></button></span>
            @endif
        @endforeach
        <button type="button" @click="menu = true" class="flex min-h-16 flex-col items-center justify-center gap-1 text-xs text-soft"><x-icon name="menu" size="22" />Menu</button>
    </nav>

    {{-- Saldo untuk pilihan rekening di semua formulir --}}
    <script type="application/json" id="saldo">{!! json_encode((object) app(App\Services\Ledger::class)->accounts(book(), true)->mapWithKeys(fn ($a) => [$a->id => [($a->type === 'credit' ? 'Tagihan ' : 'Saldo ').money($a->type === 'credit' ? 0.0 - $a->balance : $a->balance), $a->balance < 0, App\Support\Brands::of($a)->color]])->all(), JSON_HEX_TAG | JSON_HEX_AMP) !!}</script>

    @if ($writes)
    {{-- Lembar catat cepat --}}
    <div x-cloak x-show="$store.sheet.open" x-init="$store.sheet.open = @js($sheetFailed)" class="fixed inset-0 z-50 flex items-end justify-center sm:items-center sm:p-6">
        <div x-show="$store.sheet.open" x-transition.opacity @click="$store.sheet.open = false" class="absolute inset-0 bg-black/60"></div>
        <section role="dialog" aria-modal="true" aria-labelledby="sheet-title" x-show="$store.sheet.open"
            x-transition:enter="transition duration-200 ease-out" x-transition:enter-start="translate-y-full sm:translate-y-6 sm:opacity-0" x-transition:leave="transition duration-150" x-transition:leave-end="translate-y-full sm:translate-y-6 sm:opacity-0"
            class="relative max-h-[92dvh] w-full max-w-lg overflow-y-auto overscroll-contain rounded-t-3xl border border-line bg-card px-4 pt-3 sm:rounded-3xl sm:px-6">
            <div class="mb-3 flex items-center justify-between">
                <h2 id="sheet-title" class="text-lg font-bold">Catat transaksi</h2>
                <button type="button" class="icon-btn -mr-2" @click="$store.sheet.open = false" aria-label="Tutup"><x-icon name="x" /></button>
            </div>
            @include('partials.transaction-form', ['tx' => null])
        </section>
    </div>
    @endif
</div>
@endsection
