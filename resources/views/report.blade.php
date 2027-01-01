@extends('layouts.app')
@section('title', $report['title'])
@php
    $q = ['from' => $from, 'to' => $to] + ($account ? ['akun' => $account] : []);
    $year = today()->year;
    $now = today()->format('Y-m');
    $timeless = in_array($report['slug'], ['bagan-akun', 'catatan']);
    $show = App\Support\Cell::text(...);
@endphp
@section('content')
<div class="no-print">
    <x-page :title="$report['title']" :back="route('reports')">
        @allowed('reports.print')<a class="btn btn-quiet" href="{{ route('reports.print', ['slug' => $report['slug']] + $q) }}"><x-icon name="printer" size="18" />Cetak PDF</a>@endallowed
        @allowed('reports.excel')<a class="btn btn-primary" href="{{ route('reports.excel', ['slug' => $report['slug']] + $q) }}"><x-icon name="download" size="18" />Excel</a>@endallowed
    </x-page>
    @unless ($timeless)
        <form class="mb-3 grid grid-cols-2 items-end gap-3 sm:flex sm:flex-wrap">
            @if ($accounts)
                <div class="col-span-2 sm:min-w-64"><label class="label" for="akun">Akun</label><select class="input" id="akun" name="akun"><option value="semua">Semua akun</option>@foreach ($accounts as $code => $name)<option value="{{ $code }}" @selected($code === $account)>{{ $code }} {{ $name }}</option>@endforeach</select></div>
            @endif
            <div><label class="label" for="from">Dari bulan</label><input class="input" type="month" id="from" name="from" value="{{ $from }}" required></div>
            <div><label class="label" for="to">Sampai bulan</label><input class="input" type="month" id="to" name="to" value="{{ $to }}" required></div>
            <button class="btn btn-quiet col-span-2 min-h-12">Tampilkan</button>
        </form>
        <p class="mb-4 flex flex-wrap gap-2">
            @foreach (['Bulan ini' => [$now, $now], 'Tahun ini' => [$year.'-01', $now], 'Tahun lalu' => [($year - 1).'-01', ($year - 1).'-12']] as $label => [$f, $t])
                <a class="pick {{ $f === $from && $t === $to ? 'pick-on' : '' }}" href="{{ route('reports.show', ['slug' => $report['slug'], 'from' => $f, 'to' => $t] + ($account ? ['akun' => $account] : [])) }}">{{ $label }}</a>
            @endforeach
        </p>
    @endunless
</div>
<article class="card">
    <header class="mb-4 text-center">
        <p class="text-sm text-soft">{{ book()->name.(App\Support\Tenant::isFamily() ? '' : ', '.(App\Support\Tenant::books()[App\Support\Tenant::scope()] ?? 'Pribadi')) }}</p>
        <h2 class="text-lg font-bold">{{ $report['title'] }}</h2>
        @if ($report['subtitle'])<p class="text-sm text-soft">{{ $report['subtitle'] }} (dalam {{ config('finance.symbol') }})</p>@endif
    </header>
    @if ($report['slug'] === 'catatan')
        <ol class="mx-auto flex max-w-2xl list-decimal flex-col gap-4 pl-5">@foreach ($report['rows'] as $row)<li><strong>{{ $row['cells'][0] }}.</strong> {{ $row['cells'][1] }}</li>@endforeach</ol>
    @elseif (count($report['rows']) < 1)
        <p class="py-6 text-center text-soft">Belum ada data pada periode ini.</p>
    @else
        <div class="sheet-wrap -mx-2 overflow-x-auto" tabindex="0" role="region" aria-label="{{ $report['title'] }}">
            <table class="sheet">
                <thead><tr>@foreach ($report['columns'] as $c)<th @class(['r' => in_array($c['type'], ['money', 'number']), 'max-sm:hidden print:table-cell' => $c['type'] === 'code' && $loop->first])>{{ $c['label'] }}</th>@endforeach</tr></thead>
                <tbody>
                    @foreach ($report['rows'] as $row)
                        <tr class="k-{{ $row['kind'] ?: 'row' }}">
                            @foreach ($report['columns'] as $i => $c)
                                @php($v = $show($row['cells'][$i] ?? null, $c['type']))
                                @php($label = $c['type'] === 'text' && $v !== '' && ! isset($done[$loop->parent->index]))
                                <td @class(['r' => in_array($c['type'], ['money', 'number']), 'whitespace-nowrap' => in_array($c['type'], ['code', 'date']), 'max-sm:hidden print:table-cell' => $c['type'] === 'code' && $i === 0]) @if ($label && $row['indent'] > 1) style="padding-left:{{ ($row['indent'] - 1) * 1.1 + .5 }}rem" @endif>@if ($label && $row['url'])<a class="hover:underline" href="{{ $row['url'] }}">{{ $v }}</a>@else{{ $v }}@endif</td>
                                @php($label && $done[$loop->parent->index] = true)
                            @endforeach
                        </tr>
                    @endforeach
                </tbody>
            </table>
        </div>
    @endif
    @foreach ($report['notes'] as $note)<p class="hint">{{ $note }}</p>@endforeach
</article>
@endsection
