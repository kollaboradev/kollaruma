@extends('layouts.app')
@section('title', 'Kategori & peruntukan')
@section('content')
<x-page title="Kategori & peruntukan"><a class="btn btn-quiet" href="{{ route('reports.show', 'bagan-akun') }}">Lihat bagan akun</a></x-page>
<section class="card mb-4">
    <div class="mb-3 flex items-center justify-between gap-3"><h2 class="font-semibold">Untuk siapa</h2>@allowed('beneficiaries.create')<a class="btn btn-quiet" href="{{ route('beneficiaries.create') }}"><x-icon name="plus" size="18" />Tambah</a>@endallowed</div>
    <div class="flex flex-wrap gap-2">@foreach ($beneficiaries as $r)@allowed('beneficiaries.edit', $r)<a href="{{ route('beneficiaries.edit', $r->id) }}" class="pick hover:border-accent {{ $r->is_archived ? 'text-soft line-through' : '' }}"><x-icon :name="$r->icon" size="18" />{{ $r->name }}</a>@endallowed @endforeach</div>
</section>
@foreach (['expense' => 'Kategori pengeluaran', 'income' => 'Kategori pemasukan'] as $type => $title)
    <section class="card mb-4">
        <div class="mb-2 flex items-center justify-between gap-3"><h2 class="font-semibold">{{ $title }}</h2>@allowed('categories.create')<a class="btn btn-quiet" href="{{ route('categories.create', ['type' => $type]) }}"><x-icon name="plus" size="18" />Tambah</a>@endallowed</div>
        <div class="divide-y divide-line">@foreach ($groups->get($type, collect()) as $g)
            <details class="py-1"><summary class="flex min-h-11 items-center gap-3 {{ $g->is_archived ? 'text-soft line-through' : '' }}"><x-icon :name="$g->icon" size="18" class="text-soft" /><span class="min-w-0 flex-1 truncate font-semibold">{{ $g->name }}</span><span class="text-sm text-soft tabular-nums">{{ $g->children->isEmpty() ? '' : $g->children->count().' rincian, ' }}{{ $g->code }}</span><x-icon name="chevron-right" size="18" class="chev text-soft" /></summary>
                <div class="flex flex-wrap gap-2 pt-1 pb-3">@allowed('categories.edit', $g)<a class="pick hover:border-accent" href="{{ route('categories.edit', $g->id) }}"><x-icon name="pencil" size="16" />Ubah kelompok</a>@endallowed
                    @foreach ($g->children as $c)@allowed('categories.edit')<a class="pick hover:border-accent {{ $c->is_archived ? 'text-soft line-through' : '' }}" href="{{ route('categories.edit', $c->id) }}">{{ $c->name }}</a>@endallowed @endforeach
                    @unless ($g->system_key)@allowed('categories.create')<a class="pick hover:border-accent" href="{{ route('categories.create', ['type' => $type, 'parent_id' => $g->id]) }}"><x-icon name="plus" size="16" />Rincian</a>@endallowed @endunless</div></details>
        @endforeach</div>
    </section>
@endforeach
@endsection
