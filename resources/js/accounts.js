// Pilihan rekening dengan saldo kecil di bawah namanya. <select> asli tetap ada dan tetap yang dikirim,
// jadi formulir berjalan seperti biasa bila skrip ini tidak termuat.
const data = document.getElementById('saldo');
const saldo = data ? JSON.parse(data.textContent) : {};

function paint(select, box) {
    const list = [...select.options].filter((o) => o.value || !select.required);
    const state = JSON.stringify(list.map((o) => [o.value, o.disabled])) + select.value;
    if (box.dataset.state === state) return;
    box.dataset.state = state;
    const focus = box.contains(document.activeElement) && document.activeElement.dataset.value;
    box.replaceChildren(...list.filter((o) => !o.disabled).map((o) => {
        const on = o.value === select.value;
        const [text, debt, brand] = saldo[o.value] || [];
        const button = document.createElement('button');
        button.type = 'button';
        button.dataset.value = o.value;
        button.className = `account ${on ? 'account-on' : ''} ${o.value ? '' : 'col-span-2'}`;
        button.setAttribute('role', 'radio');
        button.setAttribute('aria-checked', on);
        if (brand) button.style.setProperty('--brand', brand);
        const name = document.createElement('span');
        name.className = 'block text-sm font-semibold wrap-anywhere';
        name.textContent = o.text;
        button.append(name);
        if (text) {
            const line = document.createElement('span');
            line.className = `num block text-xs tabular-nums ${debt ? 'text-bad' : 'text-good'}`;
            line.textContent = text;
            button.append(line);
        }
        button.addEventListener('click', () => {
            select.value = o.value;
            ['input', 'change'].forEach((e) => select.dispatchEvent(new Event(e, { bubbles: true })));
            paint(select, box);
        });
        return button;
    }));
    if (focus !== false) [...box.children].find((b) => b.dataset.value === focus)?.focus();
}

document.querySelectorAll('form[method=post] select[name=account_id], form[method=post] select[name=to_account_id]').forEach((select) => {
    const box = document.createElement('div');
    box.className = 'account-list';
    box.setAttribute('role', 'radiogroup');
    box.setAttribute('aria-label', document.querySelector(`label[for="${select.id}"]`)?.textContent.trim() || 'Rekening');
    select.after(box);
    select.classList.add('sr-only');
    select.tabIndex = -1;
    select.setAttribute('aria-hidden', 'true');
    // Nilainya juga bisa diubah oleh Alpine, jadi gambar ulang pada giliran berikutnya.
    const later = () => setTimeout(() => paint(select, box), 30);
    ['input', 'change', 'click'].forEach((e) => document.addEventListener(e, later));
    later();
});
