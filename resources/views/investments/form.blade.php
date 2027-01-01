@extends('layouts.app')
@section('title', $item ? 'Ubah investasi' : 'Tambah investasi')
@php
    use App\Support\Labels;
    $types = $item ? [$item->type] : array_keys(Labels::INVESTMENT);
    $v = fn (string $k, $default = null) => old($k, $item ? ($item->$k instanceof \DateTimeInterface ? $item->$k->format('Y-m-d') : $item->$k) : $default);
    $state = ['type' => $v('type', request('jenis', 'gold')), 'brand' => $v('brand', 'galeri24'), 'weight' => in_array((string) old('unit_weight', '1'), Labels::GOLD_WEIGHTS) ? (string) old('unit_weight', '1') : '', 'quotes' => (object) $quotes];
    $about = [
        'stock' => ['code' => ['Kode saham', 'Misalnya: BBCA', 'required'], 'name' => ['Nama perusahaan', '']],
        'crypto' => ['code' => ['Kode kripto', 'Misalnya: BTC, ETH', 'required'], 'name' => ['Nama', '']],
        'mutual_fund' => ['name' => ['Nama reksa dana', '', 'required'], 'manager' => ['Manajer investasi', '']],
        'bond' => ['name' => ['Nama atau seri', 'Misalnya: ORI, SR, ST', 'required']],
        'deposit' => ['name' => ['Nama deposito', 'Misalnya: Deposito 12 bulan', 'required']],
        'p2p' => ['name' => ['Nama pendanaan', '', 'required']],
        'business' => ['name' => ['Nama usaha', '', 'required']],
        'gold' => ['name' => ['Nama', $item ? '' : 'Kosongkan untuk memakai merek dan berat']],
    ];
    $place = ['gold' => 'Tempat beli atau simpan', 'stock' => 'Sekuritas', 'deposit' => 'Bank', 'business' => 'Bidang atau lokasi'];
    $sum = [['pieces', 'price'], ['quantity', 'price'], ['total'], ['fee']];
@endphp
@section('content')
<div class="mx-auto max-w-xl"><x-page :title="$item ? 'Ubah investasi' : 'Tambah investasi'" :back="$item ? route('investments.show', $item->id) : route('investments.index')" />
<form method="post" action="{{ $item ? route('investments.update', $item->id) : route('investments.store') }}" class="card flex flex-col gap-5" x-data="investment(@js($state))" @unless ($item) data-spend="{{ spend_spec($sum) }}" @endunless>@csrf @if ($item) @method('put') @endif
    @unless ($item)
        <fieldset><legend class="label">Jenis investasi</legend><div class="grid grid-cols-2 gap-2 sm:grid-cols-4">@foreach (['gold', 'stock', 'mutual_fund', 'deposit', 'bond', 'crypto', 'p2p', 'business'] as $t)<label class="pick"><input type="radio" class="sr-only" name="type" value="{{ $t }}" x-model="type"><x-icon :name="Labels::INVESTMENT_ICON[$t]" size="18" />{{ Labels::INVESTMENT[$t] }}</label>@endforeach</div></fieldset>
    @endunless
    @foreach ($types as $t)
        <fieldset class="flex min-w-0 flex-col gap-5" x-show="type === '{{ $t }}'" :disabled="type !== '{{ $t }}'">
            @if ($t === 'gold' && ! $item)
                <div><label class="label" for="brand">Merek emas</label><select class="input" id="brand" name="brand" x-model="brand">@foreach (Labels::GOLD as $k => [$l])<option value="{{ $k }}">{{ $l }}</option>@endforeach</select>
                    <p class="hint" x-show="brand === 'digital'">Emas digital di aplikasi Tring atau Tabungan Emas, belum dicetak. Kalau sudah dicetak, pilih merek batangannya.</p><p class="hint" x-show="brand === 'other'" x-cloak>Harga terkininya diisi sendiri.</p></div>
            @endif
            @foreach ($about[$t] as $n => $f)
                <div @if ($t === 'gold' && ! $item) x-show="brand === 'other'" @endif><label class="label" for="{{ $t.$n }}">{{ $f[0] }}@unless (isset($f[2])) <span class="font-normal text-soft">(opsional)</span>@endunless</label><input class="input {{ $n === 'code' ? 'uppercase' : '' }}" id="{{ $t.$n }}" name="{{ $n }}" value="{{ $v($n) }}" placeholder="{{ $f[1] }}" autocomplete="off" @if (isset($f[2]) && ! ($n === 'code' && $item && ! $item->code)) required @endif>@error($n)<p class="error">{{ $message }}</p>@enderror</div>
            @endforeach
            @if ($t === 'mutual_fund')<div><label class="label" for="kind">Jenis reksa dana</label><select class="input" id="kind" name="kind"><option value="">Pilih jenis</option>@foreach (Labels::FUND as $k => $l)<option value="{{ $k }}" @selected($v('kind') === $k)>{{ $l }}</option>@endforeach</select></div>@endif
            @unless ($item)
                @if ($t === 'gold')
                    <fieldset class="flex min-w-0 flex-col gap-5" x-show="brand !== 'digital'" :disabled="brand === 'digital'">@include('investments.amount', ['kind' => 'bar', 'p' => 'bar', 'pick' => true])</fieldset>
                    <fieldset class="flex min-w-0 flex-col gap-5" x-show="brand === 'digital'" :disabled="brand !== 'digital'">@include('investments.amount', ['kind' => 'weight', 'p' => 'dig'])<p class="hint mt-0" x-show="quote" x-text="quote"></p></fieldset>
                @else
                    @include('investments.amount', ['kind' => in_array($t, ['deposit', 'p2p', 'business']) ? 'nominal' : $t, 'p' => $t])
                @endif
                @unless (in_array($t, ['deposit', 'p2p', 'business']))<div><label class="label" for="{{ $t }}fee">Biaya <span class="font-normal text-soft">(opsional)</span></label><x-money-input name="fee" :id="$t.'fee'" /><p class="hint">{{ $t === 'gold' ? 'Biaya cetak, ongkos kirim, atau admin' : 'Biaya transaksi. Ikut dihitung sebagai modal.' }}</p></div>@endunless
            @endunless
            @if (in_array($t, ['deposit', 'bond', 'p2p']))
                <div class="grid grid-cols-2 gap-3"><div><label class="label" for="{{ $t }}rate">{{ $t === 'bond' ? 'Kupon' : 'Bunga' }} per tahun (%)</label><x-money-input name="annual_rate" :id="$t.'rate'" :symbol="false" :value="$v('annual_rate')" /></div>
                    <div><label class="label" for="{{ $t }}tax">Pajak bunga (%)</label><x-money-input name="tax_rate" :id="$t.'tax'" :symbol="false" :value="$v('tax_rate', ['deposit' => 20, 'bond' => 10, 'p2p' => 15][$t])" /></div></div>
                <div><label class="label" for="{{ $t }}due">Jatuh tempo <span class="font-normal text-soft">(opsional)</span></label><input class="input" type="date" id="{{ $t }}due" name="maturity_date" value="{{ $v('maturity_date') }}"></div>
            @endif
            @if ($t === 'deposit')<div><label class="label" for="rollover">Saat jatuh tempo</label><select class="input" id="rollover" name="rollover">@foreach (Labels::ROLLOVER as $k => $l)<option value="{{ $k }}" @selected($v('rollover', 'none') === $k)>{{ $l }}</option>@endforeach</select></div>@endif
            <div><label class="label" for="{{ $t }}platform">{{ $place[$t] ?? 'Platform' }} <span class="font-normal text-soft">(opsional)</span></label><input class="input" id="{{ $t }}platform" name="platform" value="{{ $v('platform') }}"></div>
            @if (! $item && in_array($t, ['gold', 'deposit', 'bond']))<div><label class="label" for="{{ $t }}ref">{{ $t === 'gold' ? 'Nomor seri atau sertifikat' : ($t === 'deposit' ? 'Nomor bilyet' : 'Nomor pemesanan') }} <span class="font-normal text-soft">(opsional)</span></label><input class="input" id="{{ $t }}ref" name="reference" value="{{ old('reference') }}"></div>@endif
        </fieldset>
    @endforeach
    @if ($item?->isQuoted())<label class="flex min-h-11 items-center gap-3 font-semibold"><input type="checkbox" class="size-5 accent-accent" name="auto_price" value="1" @checked($item->auto_price)>Perbarui harga otomatis</label>@endif
    @unless ($item)
        <div><label class="label" for="date">Tanggal beli</label><input class="input" type="date" id="date" name="date" value="{{ old('date', today()->toDateString()) }}" max="{{ today()->toDateString() }}" required></div>
        <div><label class="label" for="account_id">Dibayar dari rekening</label><select class="input" id="account_id" name="account_id"><option value="">Sudah dimiliki, tidak memotong saldo</option>@foreach ($accounts as $k => $n)<option value="{{ $k }}" @selected(old('account_id') === $k)>{{ $n }}</option>@endforeach</select><p class="hint" data-left aria-live="polite"></p></div>
    @endunless
    <div><label class="label" for="note">Catatan <span class="font-normal text-soft">(opsional)</span></label><input class="input" id="note" name="note" value="{{ $v('note') }}"></div>
    <button class="btn btn-primary text-base">Simpan</button>
</form>
@if ($item)<div class="mt-6"><x-delete :action="route('investments.destroy', $item->id)" confirm="Hapus beserta catatan terkait?" /></div>@endif</div>
@endsection
