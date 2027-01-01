import Alpine from 'alpinejs';
import './spend.js';
import './invest.js';
import './books.js';
import './accounts.js';
import './provider.js';
import './analysis.js';

const root = document.documentElement;

// Angka format Indonesia: titik untuk ribuan, koma untuk desimal.
const toRaw = (text) => {
    const negative = text.trim().startsWith('-');
    const [whole, ...rest] = text.replace(/[^\d,]/g, '').split(',');
    const fraction = rest.join('').slice(0, 6);
    if (!whole && !fraction) return '';
    return (negative ? '-' : '') + (whole.replace(/^0+(?=\d)/, '') || '0') + (fraction ? '.' + fraction : '');
};
const toText = (raw) => {
    if (raw === null || raw === undefined || raw === '') return '';
    const [whole, fraction = ''] = String(raw).replace('-', '').split('.');
    const trimmed = fraction.replace(/0+$/, '');
    return (String(raw).startsWith('-') ? '-' : '') + whole.replace(/\B(?=(\d{3})+(?!\d))/g, '.') + (trimmed ? ',' + trimmed : '');
};

Alpine.data('money', (initial) => ({
    raw: initial === null ? '' : String(initial),
    text: toText(initial),
    type(event) {
        const el = event.target;
        const fromEnd = el.value.length - el.selectionStart;
        this.raw = toRaw(el.value);
        const typing = el.value.trim() === '-' ? '-' : /,\d*$/.test(el.value) ? toText(this.raw.split('.')[0] || '0') + ',' + el.value.split(',')[1].replace(/\D/g, '').slice(0, 6) : toText(this.raw);
        this.text = typing;
        el.value = typing;
        const at = Math.max(0, typing.length - fromEnd);
        el.setSelectionRange(at, at);
    },
}));

Alpine.data('transaction', (state) => ({
    type: 'expense',
    account: '',
    group: null,
    category: null,
    person: '',
    ...state,
    pick(id, person = null) {
        this.group = this.category = id;
        this.person = person ? String(person) : '';
    },
    init() {
        const known = [...this.$root.querySelectorAll('[name=account_id] option')].map((o) => o.value);
        if (!this.account) {
            const last = localStorage.getItem('account');
            this.account = known.includes(last) ? last : (known[0] ?? '');
        }
        this.$nextTick(() => { this.$root.querySelector('[name=account_id]').value = this.account; });
        this.$watch('account', (v) => localStorage.setItem('account', v));
    },
}));

Alpine.store('sheet', { open: false });
Alpine.data('themeToggle', () => ({
    theme: root.dataset.theme,
    get label() { return this.theme === 'dark' ? 'Ganti ke tampilan siang' : 'Ganti ke tampilan malam'; },
    sync() { this.theme = root.dataset.theme; },
    toggle() {
        this.theme = this.theme === 'dark' ? 'light' : 'dark';
        root.dataset.theme = this.theme;
        localStorage.setItem('theme', this.theme);
        document.querySelector('meta[name=theme-color]').content = getComputedStyle(root).getPropertyValue('--page').trim();
        window.dispatchEvent(new Event('theme'));
    },
}));

Alpine.start();

if (document.querySelector('[data-pdf]')) import('./print.js');

// Pustaka grafik hanya dimuat di halaman yang memakainya.
if (document.querySelector('canvas[data-chart]')) import('./charts.js');

document.addEventListener('submit', (e) => {
    if (e.defaultPrevented) return;
    if (e.target.dataset.sending) return e.preventDefault();
    if (e.target.method === 'post') e.target.dataset.sending = '1';
});
window.addEventListener('pageshow', () => document.querySelectorAll('[data-sending]').forEach((f) => delete f.dataset.sending));

if ('serviceWorker' in navigator && window.isSecureContext) navigator.serviceWorker.register('/sw.js');

// Catatan pasangan ikut tampil: halaman ringkasan dimuat ulang saat dibuka kembali setelah ditinggal.
let left = 0;
document.addEventListener('visibilitychange', () => {
    if (document.hidden) left = Date.now();
    else if (left && Date.now() - left > 30000 && document.querySelector('[data-live]') && !Alpine.store('sheet').open) location.reload();
});
