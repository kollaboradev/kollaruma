{{-- Tombol tampilan siang atau malam. Boleh dipasang lebih dari satu di halaman yang sama. --}}
<button type="button" {{ $attributes->class('icon-btn border border-line bg-card') }} x-data="themeToggle" @click="toggle" @theme.window="sync" :aria-label="label" :title="label" aria-label="Ganti tampilan siang atau malam">
    <span class="inline-flex" x-show="theme === 'dark'" x-cloak><x-icon name="sun" /></span><span class="inline-flex" x-show="theme !== 'dark'"><x-icon name="moon" /></span>
</button>
