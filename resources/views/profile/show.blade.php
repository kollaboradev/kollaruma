@extends(App\Support\Tenant::member() ? 'layouts.app' : 'layouts.plain', ['wide' => true])
@section('title', 'Profil saya')
@php
    use App\Support\Tenant;
    $p = $user->profile;
    $child = Tenant::isChild();
    $pw = $errors->getBag('updatePassword');
    $codes = $errors->getBag('confirmTwoFactorAuthentication');
    $two = $user->two_factor_confirmed_at !== null;
    $pending = ! $two && $user->two_factor_secret;
@endphp
@section('content')
<x-page title="Profil saya" />
<div class="grid grid-cols-1 gap-4 md:grid-cols-2">
    <form method="post" action="{{ route('profile.update') }}" class="card flex flex-col gap-4 self-start" x-data="avatar(@js(old('avatar_url', $p?->avatar_url)))">@csrf @method('put')<h2 class="font-semibold">Nama dan foto</h2>
        <div class="flex items-center gap-4"><span class="inline-flex size-16 items-center justify-center overflow-hidden rounded-full bg-raised text-soft"><img x-show="value" x-cloak :src="value" alt="Foto profil" class="size-full object-cover"><span x-show="!value"><x-icon name="user" size="28" /></span></span>
            <div class="flex flex-wrap gap-2"><label class="btn btn-quiet cursor-pointer has-focus-visible:outline-2">Pilih foto<input type="file" accept="image/*" class="sr-only" @change="pick($event)"></label><button type="button" class="btn btn-quiet" x-show="value" x-cloak @click="value = ''">Hapus foto</button></div><input type="hidden" name="avatar_url" :value="value"></div>
        <p class="error" x-show="error" x-text="error" x-cloak></p>@error('avatar_url')<p class="error">{{ $message }}</p>@enderror
        <x-field name="nickname" label="Nama panggilan" :value="old('nickname', $p?->nickname)" maxlength="40" hint="Dipakai untuk menyapa Anda di Beranda." optional />
        @unless ($child)<x-field name="full_name" label="Nama lengkap" :value="old('full_name', $p?->full_name)" maxlength="120" autocomplete="name" optional />@endunless
        <button class="btn btn-primary">Simpan profil</button></form>

    <form method="post" action="{{ route('user-password.update') }}" class="card flex flex-col gap-4 self-start">@csrf @method('put')<h2 class="font-semibold">Kata sandi</h2>
        <x-field name="current_password" bag="updatePassword" label="Kata sandi sekarang" type="password" autocomplete="current-password" />
        <x-field name="password" bag="updatePassword" label="Kata sandi baru" type="password" autocomplete="new-password" minlength="8" />
        <x-field name="password_confirmation" bag="updatePassword" label="Ulangi kata sandi baru" type="password" autocomplete="new-password" minlength="8" />
        <button class="btn btn-primary">Ganti kata sandi</button><p class="hint mt-0">Perangkat lain dikeluarkan setelah kata sandi diganti.</p></form>

    <section class="card self-start" id="dua-langkah" aria-labelledby="two"><h2 id="two" class="font-semibold">Verifikasi dua langkah</h2>
        @if ($two)
            <p class="mt-1 flex items-center gap-2"><x-icon name="circle-check" class="text-good" />Aktif. Kode dari aplikasi autentikator diminta setiap kali masuk.</p>
            @if (session('status') === 'two-factor-authentication-confirmed' || session('status') === 'recovery-codes-generated')<p class="mt-4 text-sm text-soft">Simpan kode cadangan ini di tempat aman. Setiap kode hanya bisa dipakai sekali bila ponsel Anda hilang.</p><ul class="mt-2 grid grid-cols-1 gap-1 rounded-xl bg-raised p-3 font-data text-sm sm:grid-cols-2">@foreach ($user->recoveryCodes() as $c)<li>{{ $c }}</li>@endforeach</ul>@endif
            <div class="mt-4 flex flex-wrap gap-2"><form method="post" action="{{ route('two-factor.regenerate-recovery-codes') }}">@csrf<button class="btn btn-quiet">Buat kode cadangan baru</button></form><form method="post" action="{{ route('two-factor.disable') }}">@csrf @method('delete')<button class="btn btn-danger">Matikan</button></form></div>
        @elseif ($pending)
            <ol class="mt-2 list-decimal space-y-1 pl-5"><li>Buka aplikasi autentikator di ponsel.</li><li>Pindai gambar ini, atau ketik kuncinya.</li><li>Masukkan 6 angka yang muncul.</li></ol>
            <div class="my-4 inline-block rounded-xl bg-white p-3">{!! $user->twoFactorQrCodeSvg() !!}</div><p class="mb-4 text-sm text-soft">Kunci: <span class="font-data wrap-anywhere">{{ decrypt($user->two_factor_secret) }}</span></p>
            <form method="post" action="{{ route('two-factor.confirm') }}" class="flex flex-col gap-3">@csrf<x-field name="code" bag="confirmTwoFactorAuthentication" label="Kode 6 angka" inputmode="numeric" autocomplete="one-time-code" /><button class="btn btn-primary">Aktifkan</button></form>
            <form method="post" action="{{ route('two-factor.disable') }}" class="mt-2">@csrf @method('delete')<button class="min-h-11 text-sm underline">Batalkan</button></form>
        @else
            <p class="mt-1 mb-4 text-soft">Setelah kata sandi, aplikasi meminta kode dari ponsel Anda. Orang yang tahu kata sandi Anda tetap tidak bisa masuk.{{ Tenant::member()?->role?->isOwner() ? ' Sangat disarankan untuk Pemilik.' : '' }}</p>
            <form method="post" action="{{ route('two-factor.enable') }}">@csrf<button class="btn btn-primary">Aktifkan verifikasi</button></form>
        @endif
    </section>

    <section class="card self-start" aria-labelledby="dev"><h2 id="dev" class="font-semibold">Perangkat yang sedang masuk</h2>
        <div class="mt-2 divide-y divide-line">@foreach ($sessions as $s)<div class="flex items-center gap-3 py-3"><span class="badge size-10"><x-icon :name="str_contains($s->device, 'iPhone') || str_contains($s->device, 'Android') ? 'smartphone' : 'laptop'" /></span><span class="min-w-0 flex-1"><span class="block truncate font-semibold">{{ $s->device }}</span><span class="block text-sm text-soft">{{ $s->current ? 'Perangkat ini' : 'Terakhir aktif '.$s->seen->diffForHumans() }}{{ $s->ip ? ', '.$s->ip : '' }}</span></span>@unless ($s->current)<form method="post" action="{{ route('profile.sessions.end', $s->key) }}">@csrf @method('delete')<button class="btn btn-quiet px-3 text-sm">Keluarkan</button></form>@endunless</div>@endforeach</div>
        @if ($sessions->count() > 1)<form method="post" action="{{ route('profile.sessions.others') }}" class="mt-3">@csrf @method('delete')<button class="btn btn-quiet">Keluarkan semua perangkat lain</button></form>@endif</section>

    <section class="card self-start"><h2 class="font-semibold">Email</h2><p class="mt-1 mb-4 wrap-anywhere">{{ $user->email }}</p><a class="btn btn-quiet" href="{{ route('profile.email') }}">Ganti email</a></section>
    <section class="card self-start"><h2 class="font-semibold">Data dan akun</h2><p class="hint mt-1 mb-4">Kata sandi diminta lagi untuk kedua tindakan ini.</p><div class="flex flex-wrap gap-2"><a class="btn btn-quiet" href="{{ route('profile.export') }}"><x-icon name="download" size="18" />Ekspor data</a><a class="btn btn-danger" href="{{ route('profile.delete') }}">Hapus akun</a></div></section>
    <section class="card md:col-span-2"><h2 class="font-semibold">Pasang di iPhone</h2><ol class="mt-2 list-decimal space-y-1 pl-5"><li>Buka alamat ini di Safari.</li><li>Tekan tombol Bagikan.</li><li>Pilih Tambah ke Layar Utama, lalu Tambah.</li></ol></section>
</div>
@endsection
