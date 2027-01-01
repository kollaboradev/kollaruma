{{-- Pilihan bank, e-wallet, kartu kredit, atau paylater sesuai jenis rekening, dan tempat logonya. --}}
@props(['value', 'logo' => null, 'names' => []])
@php($list = collect(App\Support\Brands::LIST)->map(fn ($b, $name) => [$name, explode(' ', $b[0]), $b[1], $b[2], $b[3]])->values())
<div x-data="provider(@js(['value' => (string) $value, 'logo' => (string) $logo, 'list' => $list, 'kinds' => App\Support\Brands::KINDS, 'names' => $names]))" x-show="groups.length" x-cloak>
    <input type="hidden" name="institution" :value="value">
    <input type="hidden" name="logo" :value="logo">
    <p class="label" id="provider-label" x-text="title"></p>
    <div x-show="!open" class="flex min-h-14 items-center gap-3 rounded-xl border border-line bg-raised py-2 pr-2 pl-3">
        <span class="brand size-10" :class="logo && 'brand-logo'" :style="chosen && !logo ? `--brand:${chosen[2]};--brand-ink:${chosen[3]}` : ''" aria-hidden="true"><template x-if="logo"><img :src="logo" alt=""></template><span x-show="!logo" x-text="chosen ? chosen[4] : value.slice(0, 2).toUpperCase()"></span></span>
        <span class="min-w-0 flex-1 font-semibold wrap-anywhere" x-text="value"></span>
        <button type="button" class="btn btn-quiet px-3" x-ref="change" @click="show()">Ganti</button>
    </div>
    <div x-show="open">
        <div x-show="groups.length > 1" class="mb-2 grid grid-cols-2 gap-1 rounded-xl bg-raised p-1">
            <template x-for="g in groups" :key="g.kind"><button type="button" class="min-h-11 rounded-lg px-2 text-sm font-semibold" :class="g.kind === active ? 'bg-accent text-on-accent' : 'text-soft'" :aria-pressed="g.kind === active" @click="kind = g.kind; search = ''" x-text="g.label"></button></template>
        </div>
        <input type="search" class="input" x-model="search" x-ref="search" placeholder="Cari nama" aria-label="Cari penyedia" autocomplete="off" @keydown.enter.prevent="matches.length === 1 && pick(matches[0][0])">
        <div class="mt-2 max-h-80 overflow-y-auto" role="group" aria-labelledby="provider-label">
            <div class="provider-grid"><template x-for="p in matches" :key="p[0]"><button type="button" class="provider" @click="pick(p[0])"><span class="brand size-10" :style="`--brand:${p[2]};--brand-ink:${p[3]}`" aria-hidden="true" x-text="p[4]"></span><span x-text="p[0]"></span></button></template></div>
            <p x-show="!matches.length" class="py-2 text-sm text-soft">Tidak ada di daftar.</p>
        </div>
        <button type="button" class="btn btn-quiet mt-2 w-full" x-show="search.trim()" @click="pick(search.trim())"><span class="truncate" x-text="`Pakai “${search.trim()}”`"></span></button>
        <p class="hint" x-show="!search.trim()">Tidak ada di daftar? Ketik namanya di kolom cari.</p>
    </div>
    <div x-show="!open" class="mt-2 flex flex-wrap items-center gap-2">
        <label class="btn btn-quiet cursor-pointer has-focus-visible:outline-2 has-focus-visible:outline-accent"><x-icon name="plus" size="18" /><span x-text="logo ? 'Ganti logo' : 'Pasang logo'"></span><input type="file" accept="image/*" class="sr-only" @change="read($event)"></label>
        <button type="button" class="btn btn-quiet" x-show="logo" @click="logo = ''">Hapus logo</button>
        <p class="w-full text-sm" :class="error ? 'text-bad' : 'text-soft'" aria-live="polite" x-text="error || 'Tanpa logo, rekening memakai huruf dengan warna penyedianya.'"></p>
    </div>
</div>
