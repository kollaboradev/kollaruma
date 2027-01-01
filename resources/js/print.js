import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.min.mjs';
import worker from 'pdfjs-dist/legacy/build/pdf.worker.min.mjs?url';

// Pratinjau menggambar PDF yang sama dengan yang dicetak dan diunduh.
pdfjs.GlobalWorkerOptions.workerSrc = worker;
const root = document.querySelector('[data-pdf]');
const form = root.querySelector('form');
const pages = root.querySelector('[data-pages]');
const state = root.querySelector('[data-state]');
const print = document.querySelector('[data-print]');
const download = document.querySelector('[data-download]');
const KEY = 'cetak';
let turn = 0;
let doc = null;
let watcher = null;

try {
    const saved = JSON.parse(localStorage.getItem(KEY)) || {};
    // Arah kertas tidak dibawa ke laporan lain: tabel lebar mulai dari landscape.
    for (const [k, v] of Object.entries(saved)) {
        const el = form.elements[k];
        if (!el || k === 'orientation') continue;
        if (el.type === 'checkbox') el.checked = v === '1';
        else el.value = v;
    }
} catch { /* pilihan tersimpan rusak: pakai bawaan */ }

const address = () => {
    const url = new URL(root.dataset.pdf);
    for (const [k, v] of new FormData(form)) url.searchParams.set(k, v);
    return url;
};

async function paint(holder) {
    if (holder.firstChild) return;
    const page = await holder.doc.getPage(Number(holder.dataset.page));
    const base = page.getViewport({ scale: 1 });
    const view = page.getViewport({ scale: (holder.clientWidth / base.width) * Math.min(2, devicePixelRatio || 1) });
    const canvas = document.createElement('canvas');
    canvas.width = view.width;
    canvas.height = view.height;
    canvas.className = 'block w-full';
    if (holder.firstChild) return;
    holder.append(canvas);
    await page.render({ canvasContext: canvas.getContext('2d'), viewport: view }).promise;
}

async function refresh() {
    if (!form.checkValidity()) {
        state.textContent = 'Margin harus antara 0 dan 60 mm.';
        return;
    }
    const mine = ++turn;
    const url = address();
    const fields = Object.fromEntries(new FormData(form));
    localStorage.setItem(KEY, JSON.stringify({ sign: '0', ...fields }));
    print.href = url;
    url.searchParams.set('unduh', '1');
    download.href = url;
    state.textContent = 'Menyiapkan pratinjau…';
    try {
        const res = await fetch(print.href, { headers: { Accept: 'application/pdf' } });
        if (!res.ok || !res.headers.get('Content-Type')?.includes('pdf')) throw new Error(res.status);
        const next = await pdfjs.getDocument({ data: await res.arrayBuffer() }).promise;
        if (mine !== turn) return next.destroy();
        doc?.destroy();
        doc = next;
        watcher?.disconnect();
        // Halaman digambar saat terlihat saja, supaya laporan panjang tetap ringan di ponsel.
        watcher = new IntersectionObserver((list) => list.forEach((e) => (e.isIntersecting ? paint(e.target).catch(() => {}) : e.target.replaceChildren())), { rootMargin: '600px' });
        const size = (await next.getPage(1)).getViewport({ scale: 1 });
        pages.replaceChildren(...Array.from({ length: next.numPages }, (_, i) => {
            const el = document.createElement('div');
            el.dataset.page = i + 1;
            el.doc = next;
            el.className = 'w-full overflow-hidden rounded-sm border border-line bg-white shadow-lg';
            el.style.aspectRatio = `${size.width} / ${size.height}`;
            el.setAttribute('role', 'img');
            el.setAttribute('aria-label', `Halaman ${i + 1}`);
            watcher.observe(el);
            return el;
        }));
        state.textContent = `${next.numPages} halaman`;
    } catch {
        if (mine === turn) state.textContent = 'Pratinjau gagal dibuat. Periksa sambungan, lalu ubah salah satu pengaturan untuk mencoba lagi.';
    }
}

let wait;
form.addEventListener('input', () => {
    clearTimeout(wait);
    wait = setTimeout(refresh, 350);
});
form.addEventListener('submit', (e) => {
    e.preventDefault();
    refresh();
});

refresh();
