@extends(App\Support\Tenant::member() ? 'layouts.app' : 'layouts.plain', ['wide' => true])
@section('title', 'Ekspor data')
@section('content')
<div class="mx-auto w-full max-w-xl"><x-page title="Ekspor data" :back="route('profile')" />
    <section class="card mb-4"><h2 class="font-semibold">Data pribadi saya</h2><p class="hint mt-1 mb-4">Profil, rekening pribadi, transaksi, dan target yang hanya Anda yang melihat. Berkas ZIP berisi CSV untuk Excel dan JSON.</p>
        <form method="post" action="{{ route('profile.export.download') }}">@csrf<button class="btn btn-primary"><x-icon name="download" size="18" />Unduh data pribadi</button></form></section>
    @if ($shared)<section class="card"><h2 class="font-semibold">Semua data bersama keluarga</h2><p class="hint mt-1 mb-4">Tidak memuat rekening pribadi siapa pun. Unduhan ini tercatat di Riwayat aktivitas.</p>
        <form method="post" action="{{ route('profile.export.download') }}">@csrf<input type="hidden" name="shared" value="1"><button class="btn btn-quiet"><x-icon name="download" size="18" />Unduh data bersama</button></form></section>@endif</div>
@endsection
