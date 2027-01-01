@extends('layouts.app')
@section('title', ($item ? 'Ubah ' : 'Tambah ').mb_strtolower($noun))
@php
    $mine = old('_form') === 'crud';
    $value = function (string $name, array $f) use ($item, $mine) {
        if ($mine) return old($name);
        $v = $item ? $item->$name : ($f['default'] ?? null);
        return $v instanceof \DateTimeInterface ? $v->format('Y-m-d') : $v;
    };
    $state = [];
    foreach ($fields as $n => $f) {
        if (($f['type'] ?? '') === 'select') $state[$n] = (string) ($value($n, $f) ?? array_key_first($f['options']));
    }
@endphp
@section('content')
<div class="mx-auto max-w-xl">
    <x-page :title="($item ? 'Ubah ' : 'Tambah ').mb_strtolower($noun)" :back="$back">@if ($item && $route === 'ledger')<a class="btn btn-quiet" href="{{ route('ledger.show', $item->id) }}">Mutasi</a>@endif</x-page>
    <form method="post" action="{{ $item ? route($route.'.update', $item->id) : route($route.'.store') }}" class="card flex flex-col gap-5" @if ($spend) data-spend="{{ spend_spec(...$spend) }}" @endif x-data="{ f: @js((object) $state) }">
        @csrf
        @if ($item) @method('put') @endif
        <input type="hidden" name="_form" value="crud">
        @foreach ($fields as $name => $f)
            @php($type = $f['type'] ?? 'text')
            @continue($type === 'logo')
            @php($required = in_array('required', $f['rules'], true))
            <div @if (isset($f['show'])) x-show="{{ $f['show'] }}" @endif>
                @if ($type === 'checkbox')
                    <label class="flex min-h-11 items-center gap-3 font-semibold"><input type="checkbox" name="{{ $name }}" value="1" class="size-5 accent-accent" @checked($value($name, $f))>{{ $f['label'] }}</label>
                @elseif ($type === 'provider')
                    <x-provider :value="$value($name, $f)" :logo="$value('logo', $fields['logo'])" :names="$f['names']" />
                    @error('logo')<p class="error">{{ $message }}</p>@enderror
                @elseif ($type === 'icon')
                    <fieldset><legend class="label">{{ $f['label'] }}</legend>
                        <div class="flex flex-wrap gap-2">
                            @foreach (App\Support\Labels::ICONS as $i)
                                <label class="pick size-11 justify-center px-0!"><input type="radio" name="{{ $name }}" value="{{ $i }}" class="sr-only" aria-label="{{ $i }}" @checked($value($name, $f) === $i)><x-icon :name="$i" /></label>
                            @endforeach
                        </div>
                    </fieldset>
                @else
                    <label class="label" for="{{ $name }}">{{ $f['label'] }}@unless ($required) <span class="font-normal text-soft">(opsional)</span>@endunless</label>
                    @if ($type === 'select')
                        <select class="input" id="{{ $name }}" name="{{ $name }}" x-model="f.{{ $name }}">
                            @foreach ($f['options'] as $k => $label)<option value="{{ $k }}" @selected((string) $k === $state[$name])>{{ $label }}</option>@endforeach
                        </select>
                    @elseif ($type === 'money' || $type === 'decimal')
                        <x-money-input :name="$name" :value="$value($name, $f)" :symbol="$type === 'money'" />
                    @else
                        <input class="input" id="{{ $name }}" name="{{ $name }}" type="{{ $type }}" value="{{ $value($name, $f) }}" @required($required) @if ($type === 'number') inputmode="numeric" @endif>
                    @endif
                @endif
                @if ($spend && $name === 'account_id')<p class="hint" data-left aria-live="polite"></p>@endif
                @if (isset($f['hint']))<p class="hint">{{ $f['hint'] }}</p>@endif
                @error($name)<p class="error">{{ $message }}</p>@enderror
            </div>
        @endforeach
        <button class="btn btn-primary text-base">Simpan</button>
    </form>
    @if ($item)
        <section class="card mt-4" aria-labelledby="del"><h2 id="del" class="font-semibold">Hapus {{ mb_strtolower($noun) }}</h2>
            @if ($blocked)<p class="hint">{{ $blocked }}</p>@endif
            @if ($moveTo)
                <form method="post" action="{{ route($route.'.destroy', $item->id) }}" class="mt-3 flex flex-col gap-3">@csrf @method('delete')
                    <div><label class="label" for="move_to">Pindahkan transaksinya ke</label><select class="input" id="move_to" name="move_to" required><option value="">Pilih akun</option>@foreach ($moveTo as $k => $l)<option value="{{ $k }}">{{ $l }}</option>@endforeach</select>@error('move_to')<p class="error">{{ $message }}</p>@enderror</div>
                    <button class="btn btn-danger self-start"><x-icon name="trash-2" size="18" />Pindahkan lalu hapus</button></form>
            @elseif (! $blocked)
                <div class="mt-3"><x-delete :action="route($route.'.destroy', $item->id)" confirm="Hapus beserta catatan terkait?" /></div>
            @endif</section>
    @endif
</div>
@endsection
