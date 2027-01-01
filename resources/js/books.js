// Perhitungan langsung di halaman saldo awal dan pembayaran paylater. Server menghitung ulang saat menyimpan.
const rupiah = (n, s) => (n < 0 ? '-' : '') + s + Math.round(Math.abs(n)).toLocaleString('id-ID');
// Alpine mengisi kolom tersembunyi sesudah peristiwa input, jadi hitung pada giliran berikutnya.
const watch = (form, update) => {
    const later = () => setTimeout(update, 20);
    ['input', 'change'].forEach((e) => form.addEventListener(e, later));
    later();
};

document.querySelectorAll('form[data-opening]').forEach((form) => {
    const { symbol, owned } = JSON.parse(form.dataset.opening);
    watch(form, () => {
        const total = [...form.querySelectorAll('[data-sign]')].reduce((t, d) => t + d.dataset.sign * (Number(d.querySelector('input[type=hidden]').value) || 0), owned);
        form.querySelector('[data-capital]').textContent = rupiah(total, symbol);
    });
});

document.querySelectorAll('form[data-credit]').forEach((form) => {
    const target = form.querySelector('[name=transaction_id]');
    const tenor = form.querySelector('#tenor');
    const pick = () => {
        const n = target.selectedOptions[0].dataset.tenor;
        tenor.value = [...tenor.options].some((o) => o.value === n) ? n : '1';
    };
    target.addEventListener('change', pick);
    pick();
    watch(form, () => {
        const { left, amount } = target.selectedOptions[0].dataset;
        const n = amount ? Number(tenor.value) : 1;
        form.querySelector('[data-tenor-field]').hidden = !amount;
        const paid = Number(form.querySelector('[name=paid]').value) || 0;
        let share = n > 1 ? Math.round(amount / n) : Number(left);
        // Cicilan terakhir ikut menutup sisa pembulatan.
        if (Number(left) - share < n) share = Number(left);
        const principal = Math.min(paid, share);
        // Tanpa cicilan, server yang menghitung pokoknya.
        form.querySelector('[name=principal]').value = n > 1 ? principal : '';
        form.querySelector('[data-principal]').textContent = rupiah(principal, form.dataset.credit);
        form.querySelector('[data-interest]').textContent = rupiah(paid - principal, form.dataset.credit);
    });
});
