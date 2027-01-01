import Alpine from 'alpinejs';

// Kirim ke server dan terima JSON. Semua hitungan tetap di server.
const send = async (el, body, signal) => {
    const r = await fetch(el.dataset.url, { method: 'POST', signal, headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-CSRF-TOKEN': el.dataset.token }, body: JSON.stringify(body) });
    const data = r.status === 204 ? null : await r.json().catch(() => null);
    if (!r.ok) throw new Error(r.status === 429 ? 'Terlalu sering meminta. Coba lagi nanti.' : (r.status === 503 && data?.message) || 'Belum berhasil. Periksa koneksi, lalu coba lagi.');
    return data;
};

Alpine.data('story', (data) => ({
    data, busy: false, error: '',
    async ask() {
        this.busy = true;
        this.error = '';
        try {
            this.data = await send(this.$root, {});
            for (const [n, text] of Object.entries(this.data.langkah)) {
                const el = document.querySelector(`[data-story="${n}"]`);
                if (el) { el.textContent = text; el.hidden = false; }
            }
        } catch (e) { this.error = e.message; }
        this.busy = false;
    },
}));

Alpine.data('plan', (done) => ({
    done, error: '',
    count(keys) { return `${keys.filter((k) => this.done.includes(k)).length} dari ${keys.length}`; },
    async save({ target }) {
        const { value: key, checked } = target;
        const set = (on) => { this.done = on ? [...this.done, key] : this.done.filter((k) => k !== key); target.checked = on; };
        set(checked);
        this.error = '';
        try { await send(this.$root, { key, done: checked }); } catch (e) { set(!checked); this.error = e.message; }
    },
}));

Alpine.data('whatIf', () => ({
    result: null, error: '', wait: null, call: null,
    later() { clearTimeout(this.wait); this.wait = setTimeout(() => this.run(), 350); },
    async count() {
        clearTimeout(this.wait);
        document.activeElement?.blur();
        await this.run();
        this.$nextTick(() => this.$refs.hasil.scrollIntoView({ block: 'start', behavior: 'smooth' }));
    },
    async run() {
        const f = Object.fromEntries(new FormData(this.$root.querySelector('form')));
        const x = { spend: Number(f.spend) * Number(f.sign), class: f.class, instalment: Number(f.instalment), tenor: Number(f.tenor) || 1, kind: f.kind, saving: Number(f.saving) };
        this.call?.abort();
        this.error = '';
        if (!x.spend && !x.instalment && !x.saving) { this.result = null; return; }
        this.call = new AbortController();
        try { this.result = await send(this.$root, x, this.call.signal); } catch (e) { if (e.name !== 'AbortError') { this.result = null; this.error = e.message; } }
    },
}));
