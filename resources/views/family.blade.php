@extends('layouts.app')
@section('title', 'Anggota keluarga')
@php
    use App\Support\Labels;
    use App\Support\Tenant;
    $me = Tenant::member();
    $manage = Tenant::may('members.manage');
    $icons = ['husband' => 'user', 'wife' => 'heart', 'child' => 'baby', 'parent' => 'users', 'other' => 'user'];
    $e = $errors->getBag('invite');
@endphp
@section('content')
<x-page title="Anggota keluarga">@allowed('roles.index')<a class="btn btn-quiet" href="{{ route('roles.index') }}"><x-icon name="shield" size="18" />Peran dan izin</a>@endallowed</x-page>
@if (session('invite_url'))
    <section class="card mb-4" x-data="{ done: false }"><h2 class="font-semibold">Tautan undangan</h2><p class="hint mt-1 mb-3">Bisa dikirim lewat WhatsApp bila emailnya tidak masuk. Tautan ini hanya tampil sekali.</p><div class="flex gap-2"><input class="input" readonly value="{{ session('invite_url') }}" aria-label="Tautan undangan" x-ref="url" @focus="$el.select()"><button type="button" class="btn btn-quiet" @click="navigator.clipboard?.writeText($refs.url.value).then(() => done = true); $refs.url.select()" x-text="done ? 'Tersalin' : 'Salin'">Salin</button></div></section>
@endif
<div class="grid grid-cols-1 gap-4 lg:grid-cols-2">
    <section class="card lg:col-span-2" aria-labelledby="login"><h2 id="login" class="font-semibold">Akun yang bisa masuk</h2>
        <div class="mt-2 divide-y divide-line">
        @foreach ($accounts as $m)
            @php($self = $m->user_id === auth()->id())
            <div class="py-3"><div class="flex items-center gap-3"><x-avatar :profile="$m->profile" size="size-10" />
                <span class="min-w-0 flex-1"><span class="block truncate font-semibold">{{ $m->profile?->name ?: 'Belum mengisi nama' }}{{ $self ? ' (Anda)' : '' }}</span><span class="block truncate text-sm text-soft">{{ Labels::RELATION[$m->relationship] }}@if ($mail = $emails->get($m->user_id)?->email), {{ $mail }}@endif</span></span>
                <span class="text-right text-sm"><span class="block font-semibold">{{ $m->role->name }}</span>@if ($m->status !== 'active')<span class="block text-bad">{{ Labels::MEMBER_STATUS[$m->status] }}</span>@endif</span></div>
                @if ($manage)
                    <details class="mt-1 ml-13" @if ($errors->has('member')) open @endif><summary class="inline-flex min-h-11 items-center text-sm text-soft underline">Ubah peran atau akses</summary>
                        <form method="post" action="{{ route('family.member.update', $m->id) }}" class="my-3 grid items-end gap-3 sm:grid-cols-3">@csrf @method('put')
                            <div><label class="label" for="role{{ $m->id }}">Peran</label><select class="input" id="role{{ $m->id }}" name="role_id">@foreach ($roles->push($m->role)->unique('id') as $r)<option value="{{ $r->id }}" @selected($r->id === $m->role_id)>{{ $r->name }}</option>@endforeach</select></div>
                            <div><label class="label" for="rel{{ $m->id }}">Hubungan</label><select class="input" id="rel{{ $m->id }}" name="relationship">@foreach (Labels::RELATION as $k => $l)<option value="{{ $k }}" @selected($k === $m->relationship)>{{ $l }}</option>@endforeach</select></div>
                            <button class="btn btn-primary min-h-12">Simpan</button></form>
                        @unless ($self)
                            <div class="flex flex-wrap gap-2">
                                <form method="post" action="{{ route('family.member.update', $m->id) }}">@csrf @method('put')<input type="hidden" name="status" value="{{ $m->status === 'active' ? 'suspended' : 'active' }}"><button class="btn btn-quiet">{{ $m->status === 'active' ? 'Nonaktifkan akses' : 'Aktifkan lagi' }}</button></form>
                                <form method="post" action="{{ route('family.member.update', $m->id) }}" x-data="{ ask: false }" class="flex flex-wrap items-center gap-2">@csrf @method('put')<input type="hidden" name="status" value="removed"><button type="button" class="btn btn-danger" x-show="!ask" @click="ask = true">Keluarkan</button><span x-show="ask" x-cloak class="text-sm">Aksesnya langsung hilang. Catatan bersama tetap ada.</span><button class="btn btn-danger" x-show="ask" x-cloak>Ya, keluarkan</button><button type="button" class="btn btn-quiet" x-show="ask" x-cloak @click="ask = false">Batal</button></form>
                            </div>
                        @endunless</details>
                @endif
            </div>
        @endforeach
        </div>
        @foreach ($invitations as $i)
            <div class="flex flex-wrap items-center gap-3 border-t border-line py-3"><span class="badge size-10"><x-icon name="user-plus" /></span><span class="min-w-0 flex-1"><span class="block truncate font-semibold">{{ $i->email }}</span><span class="block text-sm {{ $i->isOpen() ? 'text-soft' : 'text-bad' }}">Diundang sebagai {{ $i->role->name }}, {{ $i->isOpen() ? 'berlaku sampai '.$i->expires_at->translatedFormat('j F Y') : 'sudah kedaluwarsa' }}</span></span>@if ($i->isOpen())<x-delete :action="route('family.revoke', $i->id)" label="Batalkan" confirm="Tautannya tidak bisa dipakai lagi." />@endif</div>
        @endforeach
        @error('leave')<p class="error">{{ $message }}</p>@enderror
    </section>

    @allowed('family.invite')
    <section class="card self-start" id="undang" aria-labelledby="inv"><h2 id="inv" class="font-semibold">Undang anggota</h2><p class="hint mt-1 mb-4">Undangan dikirim lewat email, berlaku 7 hari, dan hanya bisa dipakai sekali.</p>
        <form method="post" action="{{ route('family.invite') }}" class="flex flex-col gap-4" x-data="{ rel: @js($e->any() ? old('relationship') : 'wife'), role: @js($e->any() ? old('role_id') : $roles->firstWhere('key', 'manager')?->id ?? $roles->first()?->id), keys: @js($roles->pluck('key', 'id')), hints: @js(Labels::ROLE_HINT), suggest() { const k = { husband: 'manager', wife: 'manager', child: 'child' }[this.rel] ?? 'member'; this.role = Object.keys(this.keys).find((i) => this.keys[i] === k) ?? this.role } }">@csrf
            <x-field name="email" id="invite-email" bag="invite" label="Email" type="email" :value="$e->any() ? old('email') : ''" autocomplete="off" />
            <fieldset><legend class="label">Hubungan</legend><div class="flex flex-wrap gap-2">@foreach (Labels::RELATION as $k => $l)<label class="pick"><input type="radio" class="sr-only" name="relationship" value="{{ $k }}" x-model="rel" @change="suggest()">{{ $l }}</label>@endforeach</div></fieldset>
            <div><label class="label" for="role_id">Peran</label><select class="input" id="role_id" name="role_id" x-model="role">@foreach ($roles as $r)<option value="{{ $r->id }}">{{ $r->name }}</option>@endforeach</select><p class="hint" x-text="hints[keys[role]] ?? 'Peran buatan sendiri. Izinnya bisa dilihat di Peran dan izin.'"></p>@if ($e->has('role_id'))<p class="error">{{ $e->first('role_id') }}</p>@endif</div>
            <div x-show="keys[role] === 'child'" x-cloak><label class="flex items-start gap-3"><input type="checkbox" name="consent" value="1" class="mt-0.5 size-5 accent-accent" :disabled="keys[role] !== 'child'" :required="keys[role] === 'child'"><span>Saya orang tua atau wali anak ini dan menyetujui pembuatan akunnya. Yang disimpan hanya nama panggilan dan email.</span></label>@if ($e->has('consent'))<p class="error">{{ $e->first('consent') }}</p>@endif</div>
            <button class="btn btn-primary">Kirim undangan</button></form></section>
    @endallowed

    @if (Tenant::level('accounts.view') === 2)
    <section class="card self-start" aria-labelledby="who">
        <div class="mb-1 flex flex-wrap items-center justify-between gap-2"><h2 id="who" class="font-semibold">Data diri untuk laporan</h2>@allowed('members.create')<a class="btn btn-quiet" href="{{ route('members.create') }}"><x-icon name="plus" size="18" />Tambah</a>@endallowed</div>
        <p class="hint mt-0 mb-2">Dipakai untuk peruntukan belanja, analisa, dan kolom tanda tangan PDF. Tidak perlu punya akun.</p>
        @foreach ($members as $m)
            <{{ $manage ? 'a' : 'div' }} @if ($manage) href="{{ route('members.edit', $m->id) }}" @endif class="-mx-2 flex items-center gap-3 rounded-xl px-2 py-3 {{ $manage ? 'hover:bg-raised' : '' }}"><span class="badge size-10"><x-icon :name="$icons[$m->relation]" /></span>
                <span class="min-w-0 flex-1"><span class="block truncate font-semibold">{{ $m->name }}</span><span class="block text-sm text-soft">{{ implode(', ', array_filter([Labels::RELATION[$m->relation], $m->birth_date ? $m->birth_date->age.' tahun' : null, $m->occupation])) }}</span></span>
                @if ($manage)<x-icon name="chevron-right" size="18" class="text-soft" />@endif</{{ $manage ? 'a' : 'div' }}>
        @endforeach
    </section>
    @endif

    @allowed('family.update')
    <form method="post" action="{{ route('family.update') }}" class="card flex flex-col gap-4 self-start">@csrf @method('put')<h2 class="font-semibold">Data keluarga</h2>
        <x-field name="name" label="Nama keluarga" :value="$e->any() ? $home->name : old('name', $home->name)" maxlength="120" />
        <x-field name="address" label="Alamat" :value="old('address', $home->address)" optional />
        <x-field name="city" label="Kota" :value="old('city', $home->city)" hint="Muncul di kolom tanda tangan PDF." optional />
        <x-field name="phone" label="Telepon" :value="old('phone', $home->phone)" optional />
        <button class="btn btn-primary">Simpan data keluarga</button></form>
    @endallowed

    <section class="card self-start"><h2 class="font-semibold">Keluar atau hapus</h2>
        <p class="hint mt-1 mb-3">Setelah keluar, catatan bersama tetap ada di keluarga dan data pribadi Anda masih bisa diekspor.</p>
        <div class="flex flex-wrap gap-2"><form method="post" action="{{ route('leave') }}" x-data="{ ask: false }" class="flex flex-wrap items-center gap-2">@csrf<button type="button" class="btn btn-quiet" x-show="!ask" @click="ask = true">Keluar dari keluarga ini</button><button class="btn btn-danger" x-show="ask" x-cloak>Ya, keluar</button><button type="button" class="btn btn-quiet" x-show="ask" x-cloak @click="ask = false">Batal</button></form>
        @allowed('family.delete')@unless ($home->delete_at)<a class="btn btn-danger" href="{{ route('family.delete') }}">Hapus keluarga</a>@endunless @endallowed</div></section>
</div>
@endsection
