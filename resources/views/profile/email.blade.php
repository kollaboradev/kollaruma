@extends(App\Support\Tenant::member() && auth()->user()->hasVerifiedEmail() ? 'layouts.app' : 'layouts.plain', ['wide' => true])
@section('title', 'Ganti email')
@section('content')
<div class="mx-auto w-full max-w-xl"><x-page title="Ganti email" :back="route('profile')" />
    <form method="post" action="{{ route('profile.email.update') }}" class="card flex flex-col gap-4">@csrf @method('put')
        <p>Email sekarang: <span class="font-semibold wrap-anywhere">{{ auth()->user()->email }}</span></p>
        <x-field name="email" label="Email baru" type="email" :value="old('email')" autocomplete="email" hint="Aplikasi terbuka lagi setelah alamat baru ini diverifikasi." />
        <button class="btn btn-primary">Simpan dan kirim verifikasi</button></form></div>
@endsection
