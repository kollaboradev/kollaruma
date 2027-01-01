@extends('layouts.app')
@section('title', 'Data analisa')
@php
    use App\Support\Labels;
    $v = fn ($k) => old('_form') === 'profile' ? old($k) : ($values[$k] instanceof \DateTimeInterface ? $values[$k]->format('Y-m-d') : $values[$k]);
    $from = fn ($k) => in_array($k, $guessed) ? ' Diambil dari profil keluarga, silakan ubah bila berbeda.' : '';
@endphp
@section('content')
<div class="mx-auto max-w-xl"><x-page title="Data analisa" :back="route('analysis')" />
    <p class="mb-4 text-soft">Semua isian boleh dikosongkan. Yang kosong dianggap belum diisi, bukan nol, dan rasionya tidak ikut dihitung dalam skor.</p>
    <form method="post" action="{{ route('analysis.profile.update') }}" class="flex flex-col gap-4">@csrf @method('put')<input type="hidden" name="_form" value="profile">
        <section class="card flex flex-col gap-5"><h2 class="font-semibold">Tentang Anda</h2>
            <div><label class="label" for="birth_date">Tanggal lahir pencari nafkah utama</label><input class="input" type="date" id="birth_date" name="birth_date" value="{{ $v('birth_date') }}"><p class="hint">Untuk memperkirakan masa pensiun.{{ $from('birth_date') }}</p>@error('birth_date')<p class="error">{{ $message }}</p>@enderror</div>
            @foreach ([['marital', 'Status pernikahan', Labels::MARITAL, 'Menentukan target dana darurat.'], ['income_type', 'Jenis penghasilan', Labels::INCOME_TYPE, 'Penghasilan tidak tetap butuh cadangan lebih besar.'], ['health', 'Perlindungan kesehatan keluarga', Labels::HEALTH, 'Pilih yang sudah aktif untuk seluruh keluarga.']] as [$k, $l, $options, $hint])
                <div @class(['order-last' => $k === 'health'])><label class="label" for="{{ $k }}">{{ $l }}</label><select class="input" id="{{ $k }}" name="{{ $k }}"><option value="">Belum diisi</option>@foreach ($options as $o => $t)<option value="{{ $o }}" @selected($v($k) === $o)>{{ $t }}</option>@endforeach</select><p class="hint">{{ $hint }}{{ $from($k) }}</p>@error($k)<p class="error">{{ $message }}</p>@enderror</div>
            @endforeach
            <div><label class="label" for="dependants">Jumlah orang yang bergantung pada penghasilan Anda</label><input class="input" type="number" inputmode="numeric" min="0" max="20" id="dependants" name="dependants" value="{{ $v('dependants') }}"><p class="hint">Anak, orang tua, atau pasangan yang tidak bekerja. Tulis 0 bila tidak ada.{{ $from('dependants') }}</p>@error('dependants')<p class="error">{{ $message }}</p>@enderror</div>
            <div><label class="label" for="retire_age">Target usia pensiun</label><input class="input" type="number" inputmode="numeric" min="30" max="90" id="retire_age" name="retire_age" value="{{ $v('retire_age') }}"><p class="hint">Untuk menghitung kesiapan dana pensiun.</p>@error('retire_age')<p class="error">{{ $message }}</p>@enderror</div>
            <div class="order-last"><label class="label" for="life_cover">Uang pertanggungan asuransi jiwa</label><x-money-input name="life_cover" :value="$v('life_cover')" /><p class="hint">Jumlah yang diterima keluarga, bukan premi. Jumlahkan semua polis termasuk dari kantor. Tulis 0 bila belum punya.</p>@error('life_cover')<p class="error">{{ $message }}</p>@enderror</div>
        </section>
        <section class="card flex flex-col gap-1"><h2 class="font-semibold">Memang tidak ada, atau belum dicatat?</h2><p class="hint mt-0">Centang supaya rasionya dihitung sebagai nol.</p>
            @foreach (['no_debt' => 'Saya tidak punya utang', 'no_invest' => 'Saya belum punya investasi'] as $k => $l)<label class="flex min-h-11 items-center gap-3"><input type="checkbox" name="{{ $k }}" value="1" class="size-5 accent-accent" @checked($v($k))>{{ $l }}</label>@endforeach</section>
        <section class="card flex flex-col gap-5" id="asumsi"><div><h2 class="font-semibold">Asumsi pensiun</h2><p class="hint">Kosongkan untuk memakai nilai bawaan. Semua ini perkiraan, hasil sebenarnya bisa berbeda.</p></div>
            @foreach (['inflation' => 'Inflasi per tahun (%)', 'return_before' => 'Imbal hasil sebelum pensiun per tahun (%)', 'return_after' => 'Imbal hasil saat pensiun per tahun (%)', 'years' => 'Lama masa pensiun (tahun)', 'spending_share' => 'Kebutuhan saat pensiun (% dari pengeluaran sekarang)'] as $k => $l)
                <div><label class="label" for="{{ $k }}">{{ $l }}</label><x-money-input :name="$k" :value="$v($k)" :symbol="false" :placeholder="'Bawaan '.qty($defaults[$k], 2)" />@error($k)<p class="error">{{ $message }}</p>@enderror</div>
            @endforeach</section>
        <p class="text-sm text-soft">Utang dan cicilannya diatur di <a class="underline" href="{{ route('debts.index') }}">Utang</a>, tujuan di <a class="underline" href="{{ route('goals.index') }}">Target</a>, dan kelompok kategori di <a class="underline" href="{{ route('categories.index') }}">Kategori</a>.</p>
        <button class="btn btn-primary text-base">Simpan</button></form></div>
@endsection
