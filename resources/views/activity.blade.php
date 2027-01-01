@extends('layouts.app')
@section('title', 'Riwayat aktivitas')
@php use App\Support\Labels; @endphp
@section('content')
<x-page title="Riwayat aktivitas" />
<p class="mb-4 text-soft">Aktivitas pada data pribadi hanya terlihat oleh pemiliknya.</p>
@if ($people->count() > 1)
    <form class="mb-4 flex max-w-sm items-end gap-2"><div class="min-w-0 flex-1"><label class="label" for="by">Oleh</label><select class="input" id="by" name="by"><option value="">Semua anggota</option>@foreach ($people as $id => $n)<option value="{{ $id }}" @selected($by === $id)>{{ $n }}</option>@endforeach</select></div><button class="btn btn-quiet min-h-12">Terapkan</button></form>
@endif
@if ($logs->isEmpty())<x-empty icon="calendar-clock" title="Belum ada aktivitas">Perubahan data akan tercatat di sini.</x-empty>
@else
    <div class="card">@foreach ($logs->groupBy(fn ($l) => $l->created_at->toDateString()) as $rows)
        <h2 class="border-b border-line pb-1.5 text-sm font-normal text-soft {{ $loop->first ? '' : 'mt-4' }}">{{ $rows[0]->created_at->translatedFormat('l, j F Y') }}</h2>
        @foreach ($rows as $l)<div class="flex items-baseline gap-3 py-2.5"><time class="w-11 shrink-0 text-sm text-soft tabular-nums">{{ $l->created_at->format('H.i') }}</time><p class="min-w-0 flex-1 wrap-anywhere"><span class="font-semibold">{{ $l->actor?->name ?: 'Sistem' }}</span> {{ mb_strtolower(Labels::audit($l->action)) }}@if ($l->target) <span class="text-soft">{{ $l->target }}</span>@endif @if ($l->private_to)<span class="text-sm text-soft">(pribadi)</span>@endif</p></div>@endforeach
    @endforeach</div>
    @if ($logs->hasPages())<nav aria-label="Halaman" class="mt-4 flex items-center justify-between">@if ($logs->previousPageUrl())<a class="btn btn-quiet" href="{{ $logs->previousPageUrl() }}">Lebih baru</a>@else<span></span>@endif<span class="text-sm text-soft">Halaman {{ $logs->currentPage() }} dari {{ $logs->lastPage() }}</span>@if ($logs->nextPageUrl())<a class="btn btn-quiet" href="{{ $logs->nextPageUrl() }}">Lebih lama</a>@else<span></span>@endif</nav>@endif
@endif
@endsection
