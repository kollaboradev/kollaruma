@extends('layouts.app')
@section('title', 'Hapus keluarga')
@section('content')
<div class="mx-auto max-w-xl"><x-page title="Hapus keluarga" :back="route('family')" />
    <form method="post" action="{{ route('family.destroy') }}" class="card flex flex-col gap-4">@csrf @method('delete')
        <p>Semua catatan {{ book()->name }} dihapus 30 hari setelah permintaan ini, termasuk rekening pribadi setiap anggota. Selama 30 hari semua anggota mendapat email, masih bisa mengekspor datanya, dan Pemilik bisa membatalkan.</p>
        <x-field name="confirm" label="Tulis nama keluarga untuk melanjutkan" autocomplete="off" :hint="book()->name" />
        <div class="flex flex-wrap gap-2"><button class="btn btn-danger">Jadwalkan penghapusan</button><a class="btn btn-quiet" href="{{ route('family') }}">Batal</a></div></form></div>
@endsection
