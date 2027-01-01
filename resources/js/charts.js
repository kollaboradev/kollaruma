import { BarController, BarElement, CategoryScale, Chart, Filler, LinearScale, LineController, LineElement, PointElement, Tooltip } from 'chart.js';

Chart.register(BarController, BarElement, CategoryScale, Filler, LinearScale, LineController, LineElement, PointElement, Tooltip);

const color = (name) => getComputedStyle(document.documentElement).getPropertyValue(name).trim();
const compact = (v, digits = 1) => {
    const a = Math.abs(v);
    const n = (x) => x.toLocaleString('id-ID', { maximumFractionDigits: digits });
    const s = a >= 1e12 ? `${n(a / 1e12)} T` : a >= 1e9 ? `${n(a / 1e9)} M` : a >= 1e6 ? `${n(a / 1e6)} jt` : a >= 1e3 ? `${n(a / 1e3)} rb` : n(a);
    return (v < 0 ? '-' : '') + s;
};

// Warna garis yang memudar ke bawah.
const fade = (hex) => ({ chart: { ctx, chartArea } }) => {
    if (!chartArea) return 'transparent';
    const fill = ctx.createLinearGradient(0, chartArea.top, 0, chartArea.bottom);
    fill.addColorStop(0, `${hex}4d`);
    fill.addColorStop(1, `${hex}05`);
    return fill;
};

// Label nilai di titik terakhir garis pertama.
const tag = {
    id: 'tag',
    afterDatasetsDraw(chart, _, { text }) {
        const point = text && chart.getDatasetMeta(0).data.at(-1);
        if (!point) return;
        const { ctx, chartArea: area } = chart;
        ctx.save();
        ctx.font = `600 14px ${Chart.defaults.font.family}`;
        const w = ctx.measureText(text).width + 20;
        const x = Math.max(area.left, Math.min(point.x - w / 2, area.right - w));
        const y = point.y + 42 > area.bottom ? point.y - 42 : point.y + 12;
        ctx.shadowColor = 'rgb(20 25 45 / 0.18)';
        ctx.shadowBlur = 12;
        ctx.shadowOffsetY = 3;
        ctx.fillStyle = '#ffffff';
        ctx.beginPath();
        ctx.roundRect(x, y, w, 28, 8);
        ctx.fill();
        ctx.shadowColor = 'transparent';
        ctx.fillStyle = '#14193a';
        ctx.textBaseline = 'middle';
        ctx.fillText(text, x + 10, y + 15);
        ctx.restore();
    },
};
Chart.register(tag);

/** Pilihan grafik: `thin` untuk garis tipis tanpa isi, `slim` untuk batang ramping, `tag` untuk label nilai terakhir, `hero` di atas panel navy. */
function draw(canvas) {
    const { kind, labels, series, symbol, thin, slim, hero, tag: text, range } = JSON.parse(canvas.dataset.chart);
    const line = kind === 'line';
    const soft = color(hero ? '--hero-soft' : '--soft');
    const grid = hero ? 'rgb(255 255 255 / 0.12)' : color('--line');
    Chart.getChart(canvas)?.destroy();
    new Chart(canvas, {
        type: kind,
        data: {
            labels,
            datasets: series.map((s, i) => {
                const tone = Array.isArray(s.color) ? s.color.map(color) : color(s.color);
                return {
                    label: s.label,
                    order: -i,
                    data: s.data,
                    ...(line
                        ? { borderColor: tone, borderWidth: thin ? 1.5 : 2, cubicInterpolationMode: 'monotone', pointRadius: labels.length < 2 ? 4 : labels.map((_, i) => (text && i === labels.length - 1 ? 4 : 0)), pointHoverRadius: 5, pointBackgroundColor: tone, pointBorderColor: color(hero ? '--hero' : '--card'), pointBorderWidth: 2, backgroundColor: thin ? 'transparent' : fade(tone), fill: thin ? false : 'start' }
                        : { backgroundColor: tone, borderRadius: 3, maxBarThickness: slim ? 5 : 14, categoryPercentage: 0.7, barPercentage: 0.9 }),
                };
            }),
        },
        options: {
            maintainAspectRatio: false,
            animation: matchMedia('(prefers-reduced-motion: reduce)').matches ? false : { duration: 400 },
            interaction: { mode: 'index', intersect: false },
            plugins: {
                tag: { text },
                tooltip: {
                    backgroundColor: color('--card'), titleColor: color('--ink'), bodyColor: color('--ink'), borderColor: color('--line'), borderWidth: 1,
                    padding: 10, cornerRadius: 10, usePointStyle: true, boxPadding: 4,
                    callbacks: { label: (c) => ` ${c.dataset.label}: ${c.raw < 0 ? '-' : ''}${symbol}${Math.abs(c.raw).toLocaleString('id-ID', { maximumFractionDigits: 0 })}` },
                },
            },
            scales: {
                x: { grid: { display: false }, border: { display: false }, ticks: { color: soft, maxRotation: 0, autoSkipPadding: 12 } },
                y: { ...(range && { min: range[0], max: range[1] }), beginAtZero: !line || series.length > 1, grid: { color: grid }, border: { display: false }, ticks: { color: soft, maxTicksLimit: slim || thin ? 4 : 6, callback(v) { return compact(v, (this.max - this.min) / this.max < 0.15 ? 2 : 1); } } },
            },
        },
    });
}

const drawAll = () => document.querySelectorAll('canvas[data-chart]').forEach(draw);
Chart.defaults.font.family = "'Roboto Variable', sans-serif";
Chart.defaults.font.size = 13;
document.fonts.ready.then(drawAll);
window.addEventListener('theme', drawAll);
