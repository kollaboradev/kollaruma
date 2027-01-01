import Alpine from 'alpinejs';

const rp = (n) => 'Rp' + Math.round(Math.abs(n)).toLocaleString('id-ID');

// Formulir tambah investasi: isian mengikuti jenis, dan harga emas hari ini tampil sebagai pembanding.
Alpine.data('investment', (state) => ({
    custom: false,
    ...state,
    init() { this.custom = this.weight === ''; },
    get quote() {
        const list = this.quotes[this.brand];
        if (this.type !== 'gold' || !list) return '';
        const digital = this.brand === 'digital';
        const w = digital ? Object.keys(list)[0] : String(Number(this.weight));
        const q = list[w];
        if (!q) return '';
        const k = digital ? 1 / Number(w) : 1;
        return `${q[0] ? `Harga toko ${rp(q[0] * k)}, ` : ''}jual kembali ${rp(q[1] * k)} per ${digital ? 'gram' : 'keping'} (${q[2]}).`;
    },
}));

// Perkiraan untung atau rugi saat menjual.
document.querySelectorAll('form[data-gain]').forEach((form) => {
    const spec = JSON.parse(form.dataset.gain);
    const out = form.querySelector('[data-result]');
    const update = () => {
        const d = new FormData(form), n = (k) => Number(d.get(k)) || 0;
        const q = d.has('pieces') ? n('pieces') * spec.unit : d.has('share') ? spec.have * n('share') / 100 : d.has('nav') ? (n('nav') ? n('total') / n('nav') : 0) : n('quantity');
        const total = d.has('total') ? n('total') : n('price') * (d.has('pieces') ? n('pieces') : q);
        const over = q > spec.have * 1.000001 + 0.0001;
        const gain = total - n('fee') - q * spec.avg;
        out.textContent = over ? 'Jumlahnya melebihi yang dimiliki.' : total && q ? `${gain >= 0 ? 'Untung' : 'Rugi'} ${rp(gain)}, masuk laba rugi saat disimpan.` : '';
        out.className = over ? 'error mt-0 font-semibold' : 'hint mt-0';
        form.querySelector('button:not([type=button])').disabled = over;
    };
    const later = () => setTimeout(update, 30);
    ['input', 'change'].forEach((e) => form.addEventListener(e, later));
    later();
});
