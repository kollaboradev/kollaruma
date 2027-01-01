@extends(App\Support\Tenant::member() ? 'layouts.app' : 'layouts.plain', ['wide' => true])
@section('title', 'Hapus akun')
@section('content')
<div class="mx-auto w-full max-w-xl"><x-page title="Hapus akun" :back="route('profile')" />
    <form method="post" action="{{ route('profile.destroy') }}" class="card flex flex-col gap-4">@csrf @method('delete')
        <p>Akun, profil, dan semua rekening pribadi Anda langsung dihapus dan tidak bisa dikembalikan. {{ $alone ? 'Anda satu-satunya anggota, jadi seluruh catatan keluarga ini juga ikut dihapus.' : 'Catatan bersama tetap ada di keluarga, tanpa nama Anda.' }}</p>
        <p><a class="underline" href="{{ route('profile.export') }}">Ekspor data dahulu</a></p>
        <x-field name="confirm" label="Tulis HAPUS untuk melanjutkan" autocomplete="off" />
        <div class="flex flex-wrap gap-2"><button class="btn btn-danger">Hapus akun saya</button><a class="btn btn-quiet" href="{{ route('profile') }}">Batal</a></div></form></div>
@endsection
