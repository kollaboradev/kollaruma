// Menampilkan sisa saldo di formulir yang mengurangi saldo, dan menahan tombol simpan bila tidak cukup.
// Server tetap memeriksa ulang saat menyimpan.
const rupiah = (n, s) => (n < 0 ? '-' : '') + s + Math.round(Math.abs(n)).toLocaleString('id-ID');

function update(form) {
    const spec = JSON.parse(form.dataset.spend);
    const data = new FormData(form);
    const out = form.querySelector('p[data-left]');
    const button = form.querySelector('button:not([type=button])');
    const [balance, credit] = spec.balances[data.get('account_id')] || [];
    const active = Object.entries(spec.when || {}).every(([k, list]) => list.includes(data.get(k)));
    const num = (k) => Number(data.get(k)) || 0;
    let spend = active ? spec.sum.reduce((t, group) => t + group.reduce((p, k) => p * num(k), 1), 0) : 0;
    if (data.get('type') === 'expense') spend -= num('fee');
    let text = '';
    let short = false;
    if (balance !== undefined) {
        const left = balance - spend;
        short = !credit && spend > 0 && left < -0.004;
        const now = credit ? `Tagihan berjalan ${rupiah(Math.max(0, -balance), spec.symbol)}` : `Sisa saldo ${rupiah(balance, spec.symbol)}`;
        text = short ? `Saldo tidak cukup. Sisa ${rupiah(balance, spec.symbol)}, kurang ${rupiah(-left, spec.symbol)}.`
            : spend > 0 ? `${now}, menjadi ${rupiah(credit ? Math.max(0, -left) : left, spec.symbol)}` : now;
    }
    out.textContent = text;
    out.className = short ? 'error font-semibold' : 'hint';
    button.disabled = short;
}

document.querySelectorAll('form[data-spend]').forEach((form) => {
    // Alpine mengisi kolom tersembunyi sesudah peristiwa input, jadi hitung pada giliran berikutnya.
    const later = () => setTimeout(() => update(form), 30);
    ['input', 'change', 'click'].forEach((e) => form.addEventListener(e, later));
    later();
});
