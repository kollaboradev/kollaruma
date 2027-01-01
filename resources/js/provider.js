import Alpine from 'alpinejs';

const TITLE = { bank: 'Bank', savings: 'Bank', ewallet: 'E-wallet', credit: 'Kartu kredit atau paylater' };
const LIMIT = 60000;

/** Kecilkan gambar pilihan pengguna sampai muat disimpan bersama rekeningnya. */
async function shrink(file, type = 'image/png') {
    const url = URL.createObjectURL(file);
    try {
        const image = new Image();
        image.src = url;
        await image.decode();
        const [w, h] = [image.naturalWidth || 160, image.naturalHeight || 160];
        for (const size of [160, 128, 96, 64]) {
            const canvas = document.createElement('canvas');
            const scale = size / Math.max(w, h);
            canvas.width = Math.max(1, Math.round(w * scale));
            canvas.height = Math.max(1, Math.round(h * scale));
            const pen = canvas.getContext('2d');
            pen.imageSmoothingQuality = 'high';
            pen.drawImage(image, 0, 0, canvas.width, canvas.height);
            const data = canvas.toDataURL(type, 0.85);
            if (data.length <= LIMIT) return data;
        }
    } finally {
        URL.revokeObjectURL(url);
    }
    throw new Error('too large');
}

/** Foto profil: dikecilkan di perangkat sebelum dikirim, sehingga lokasi dan data lain di dalam foto ikut hilang. */
Alpine.data('avatar', (value) => ({
    value: value ?? '',
    error: '',
    async pick(event) {
        this.error = '';
        try {
            this.value = await shrink(event.target.files[0], 'image/jpeg');
        } catch {
            this.error = 'Foto ini tidak bisa dibaca. Pilih foto lain.';
        }
        event.target.value = '';
    },
}));

Alpine.data('provider', (state) => ({
    ...state,
    open: !state.value,
    search: '',
    error: '',
    filled: '',
    kind: '',
    init() {
        // Ganti jenis: penyedia yang tidak cocok dengan jenis baru dilepas.
        this.$watch('f.type', () => {
            this.search = '';
            if (this.chosen && !this.chosen[1].some((k) => k in (this.kinds[this.f.type] || {}))) {
                this.value = this.logo = '';
                this.open = true;
            }
            this.fill();
        });
    },
    get title() { return TITLE[this.f.type] || ''; },
    get chosen() { return this.list.find((p) => p[0].toLowerCase() === this.value.toLowerCase()); },
    get groups() { return Object.entries(this.kinds[this.f.type] || {}).map(([kind, label]) => ({ kind, label })); },
    get active() { return (this.groups.find((g) => g.kind === this.kind) || this.groups[0])?.kind; },
    /** Tanpa kata cari: isi tab yang dipilih. Dengan kata cari: semua tab untuk jenis rekening ini. */
    get matches() {
        const words = this.search.trim().toLowerCase();
        return this.list.filter((p) => (words ? this.groups.some((g) => p[1].includes(g.kind)) && p[0].toLowerCase().includes(words) : p[1].includes(this.active)));
    },
    show() {
        this.open = true;
        this.search = '';
        this.$nextTick(() => this.$refs.search.focus());
    },
    pick(name) {
        if (name !== this.value) this.logo = '';
        this.value = name;
        this.open = false;
        this.fill();
        this.$nextTick(() => this.$refs.change.focus());
    },
    /** Isi nama rekening dari penyedia selama pengguna belum menulis namanya sendiri. */
    fill() {
        const input = this.$root.closest('form').querySelector('[name=name]');
        if (input.value && input.value !== this.filled) return;
        const card = this.f.type === 'credit' && this.chosen?.[1].includes('cc');
        const base = this.value && (this.f.type === 'savings' ? 'Tabungan ' : card ? 'Kartu kredit ' : '') + this.value;
        const taken = (n) => this.names.some((x) => x.toLowerCase() === n.toLowerCase());
        let name = base;
        for (let i = 2; name && taken(name); i++) name = `${base} ${i}`;
        input.value = this.filled = name;
    },
    async read(event) {
        const [file] = event.target.files;
        event.target.value = '';
        if (!file) return;
        try {
            this.logo = await shrink(file);
            this.error = '';
        } catch {
            this.error = 'Gambar ini tidak bisa dipakai. Coba berkas PNG atau JPG lain.';
        }
    },
}));
