@extends('layouts.app')
@section('title', 'Cetak '.$report['title'])
@php use App\Support\Pdf; @endphp
@section('content')
<x-page :title="$report['title']" :back="route('reports.show', ['slug' => $report['slug']] + $query)">
    <a class="btn btn-quiet" data-print target="_blank" href="#"><x-icon name="printer" size="18" />Cetak</a>
    <a class="btn btn-primary" data-download href="#"><x-icon name="download" size="18" />Unduh PDF</a>
</x-page>
<div class="grid grid-cols-1 items-start gap-4 lg:grid-cols-[17rem_minmax(0,1fr)]" data-pdf="{{ route('reports.pdf', ['slug' => $report['slug']] + $query) }}">
    <form class="card flex flex-col gap-4" data-wide="{{ $wide ? 1 : 0 }}">
        <h2 class="font-semibold">Pengaturan halaman</h2>
        <fieldset><legend class="label">Kertas</legend><div class="grid grid-cols-2 gap-2">@foreach (Pdf::PAPER as $k => [$l])<label class="pick justify-center"><input type="radio" class="sr-only" name="paper" value="{{ $k }}" aria-label="{{ $l }}" @checked($k === 'a4')>{{ strtoupper($k) }}</label>@endforeach</div></fieldset>
        <fieldset><legend class="label">Arah</legend><div class="grid grid-cols-2 gap-2"><label class="pick justify-center"><input type="radio" class="sr-only" name="orientation" value="portrait" @checked(! $wide)>Portrait</label><label class="pick justify-center"><input type="radio" class="sr-only" name="orientation" value="landscape" @checked($wide)>Landscape</label></div></fieldset>
        <div class="grid grid-cols-[1fr_6.5rem] gap-2 lg:grid-cols-1 lg:gap-4"><div><label class="label" for="font">Font</label><select class="input" id="font" name="font">@foreach (Pdf::FONT as $k => $l)<option value="{{ $k }}">{{ $l }}</option>@endforeach</select></div>
            <div><label class="label" for="size">Ukuran</label><select class="input" id="size" name="size">@foreach ([7, 8, 9, 10, 11, 12] as $s)<option value="{{ $s }}" @selected($s === 9)>{{ $s }} pt</option>@endforeach</select></div></div>
        <fieldset><legend class="label">Margin (mm)</legend><div class="grid grid-cols-4 gap-2 lg:grid-cols-2">@foreach (['top' => 'Atas', 'bottom' => 'Bawah', 'left' => 'Kiri', 'right' => 'Kanan'] as $k => $l)<div><label class="mb-1 block text-sm text-soft" for="m-{{ $k }}">{{ $l }}</label><input class="input px-2.5" id="m-{{ $k }}" name="{{ $k }}" type="number" inputmode="numeric" min="0" max="60" value="15" required></div>@endforeach</div></fieldset>
        <label class="flex min-h-11 items-center gap-3"><input type="checkbox" class="size-5 accent-accent" name="sign" value="1">Kolom tanda tangan suami dan istri</label>
        <p class="hint mt-0">Cetak membuka PDF di tab baru. Di iPhone tekan Bagikan, lalu Cetak. Bila tabel terlalu lebar, hurufnya mengecil sendiri supaya semua kolom muat.</p>
    </form>
    <section aria-label="Pratinjau" class="min-w-0"><p class="mb-2 text-sm text-soft" role="status" data-state>Menyiapkan pratinjau…</p><div class="flex flex-col gap-4" data-pages></div></section>
</div>
@endsection
