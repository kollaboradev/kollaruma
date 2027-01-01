<?php

namespace App\Http\Controllers;

use App\Models\Investment;
use App\Models\InvestmentTrade;
use App\Models\MarketPrice;
use App\Services\Investments;
use App\Services\PriceFeed;
use App\Support\Labels;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;

class InvestmentController extends CrudController
{
    protected string $model = Investment::class;

    protected string $route = 'investments';

    protected string $noun = 'Investasi';

    public function __construct(private Investments $service, private PriceFeed $feed) {}

    public function index()
    {
        $all = book()->investments()->with('trades.account')->get()->sortByDesc(fn ($i) => $i->value());

        return view('investments.index', ['investments' => $all->where('quantity', '>', 0), 'closed' => $all->where('quantity', '<=', 0), 'realized' => $all->sum(fn ($i) => $i->trades->sum('realized_gain')), 'gold' => $this->goldPrices()]);
    }

    public function show(string $id)
    {
        $i = $this->find($id)->load(['trades.account', 'prices']);

        return view('investments.show', ['investment' => $i, 'accounts' => self::accountOptions(), 'quotes' => $this->quotes()]);
    }

    /** Pilih barang yang dijual, lalu lanjut ke formulir penjualannya. */
    public function sell()
    {
        return view('sell', ['title' => 'Jual investasi', 'back' => 'investments', 'items' => book()->investments()->where('quantity', '>', 0)->orderBy('type')->orderBy('name')->get()
            ->map(fn ($i) => (object) ['url' => route('investments.show', $i->id).'?jual=1#jual', 'icon' => Labels::INVESTMENT_ICON[$i->type], 'name' => $i->name, 'detail' => $i->amountText(), 'value' => $i->value()])]);
    }

    protected function form(?Model $item)
    {
        return view('investments.form', ['item' => $item, 'accounts' => self::accountOptions(), 'quotes' => $this->quotes()]);
    }

    /** Harga toko dan harga jual kembali terakhir, untuk isian formulir. */
    private function quotes(): array
    {
        $brands = array_filter(array_map(fn ($g) => $g[1], Labels::GOLD));
        $out = [];
        foreach (MarketPrice::where('kind', 'gold')->whereIn('symbol', $brands)->get() as $q) {
            $out[array_search($q->symbol, $brands)][(string) $q->weight] = [$q->store_price, $q->price, $q->date->translatedFormat('j M Y')];
        }

        return $out;
    }

    private function goldPrices()
    {
        $order = array_flip(array_filter(array_map(fn ($g) => $g[1], Labels::GOLD)));

        return MarketPrice::where('kind', 'gold')->whereIn('symbol', array_keys($order))->orderBy('weight')->get()->groupBy(fn ($q) => $order[$q->symbol])->sortBy(fn ($v, $k) => array_search($k, array_keys(Labels::GOLD)));
    }

    protected function fields(?Model $item): array
    {
        $type = $item?->type ?? request('type');
        $gold = $type === 'gold';
        $coded = in_array($type, ['stock', 'crypto']);
        $rate = in_array($type, ['bond', 'deposit', 'p2p']);
        $fields = [
            'name' => ['label' => 'Nama', 'rules' => [$gold || $coded ? 'nullable' : 'required', 'string', 'max:120']],
            'platform' => ['label' => 'Tempat', 'rules' => ['nullable', 'string', 'max:120']],
            'note' => ['label' => 'Catatan', 'rules' => ['nullable', 'string', 'max:190']],
        ];
        if (! $item) {
            $fields += [
                'type' => ['label' => 'Jenis', 'rules' => ['required', Rule::in(array_keys(Labels::INVESTMENT))]],
                'date' => ['label' => 'Tanggal beli', 'rules' => ['required', 'date_format:Y-m-d', 'before_or_equal:today']],
                'account_id' => ['label' => 'Rekening', 'rules' => ['nullable', 'uuid', self::owned('accounts')]],
                'reference' => ['label' => 'Nomor sertifikat atau bilyet', 'rules' => ['nullable', 'string', 'max:80']],
            ] + $this->amountFields($type, request('brand'));
            if ($gold) {
                $fields['brand'] = ['label' => 'Merek emas', 'rules' => ['required', Rule::in(array_keys(Labels::GOLD))]];
            }
        }
        if ($coded) {
            $fields['code'] = ['label' => 'Kode', 'rules' => [$item && ! $item->code ? 'nullable' : 'required', 'string', $type === 'stock' ? 'regex:/^[A-Za-z0-9]{4,6}$/' : 'regex:/^[A-Za-z0-9]{2,15}$/']];
        }
        if ($type === 'mutual_fund') {
            $fields['kind'] = ['label' => 'Jenis reksa dana', 'rules' => ['nullable', Rule::in(array_keys(Labels::FUND))]];
            $fields['manager'] = ['label' => 'Manajer investasi', 'rules' => ['nullable', 'string', 'max:120']];
        }
        if ($rate) {
            $fields += [
                'annual_rate' => ['label' => 'Bunga per tahun', 'rules' => ['nullable', 'numeric', 'between:0,999']],
                'tax_rate' => ['label' => 'Pajak bunga', 'rules' => ['nullable', 'numeric', 'between:0,100']],
                'maturity_date' => ['label' => 'Jatuh tempo', 'rules' => ['nullable', 'date_format:Y-m-d']],
            ];
        }
        if ($type === 'deposit') {
            $fields['rollover'] = ['label' => 'Perpanjangan', 'rules' => ['nullable', Rule::in(array_keys(Labels::ROLLOVER))]];
        }
        if ($item?->isQuoted()) {
            $fields['auto_price'] = ['label' => 'Harga otomatis', 'type' => 'checkbox', 'rules' => ['boolean']];
        }

        return $fields;
    }

    /** Isian jumlah dan harga berbeda tiap jenis; hasilnya selalu jumlah unit dan harga per unit. */
    private function amountFields(?string $type, ?string $brand): array
    {
        $qty = fn (string $label) => ['label' => $label, 'rules' => ['required', 'numeric', 'gt:0', 'max:999999999999']];
        $total = ['total' => ['label' => 'Total pembayaran', 'rules' => self::money(true, 1)]];
        $fee = ['fee' => ['label' => 'Biaya', 'rules' => self::money(false)]];

        return $fee + match (true) {
            $type === 'gold' && $brand !== 'digital' => ['unit_weight' => $qty('Berat per keping'), 'pieces' => $qty('Jumlah keping'), 'price' => ['label' => 'Harga per keping', 'rules' => self::money(true, 1)]],
            in_array($type, ['gold', 'crypto']) => ['quantity' => $qty('Jumlah')] + $total,
            $type === 'mutual_fund' => ['nav' => $qty('NAB per unit')] + $total,
            in_array($type, ['stock', 'bond']) => ['quantity' => $qty('Jumlah'), 'price' => ['label' => 'Harga', 'rules' => self::money(true, 0.000001)]],
            default => $total,
        };
    }

    /** @return array{quantity:float, price:float, fee:float} */
    private function amounts(array $d, ?Investment $i = null): array
    {
        if (isset($d['pieces'])) {
            [$q, $p] = [$d['pieces'] * $d['unit_weight'], $d['price'] / $d['unit_weight']];
        } elseif (isset($d['total'])) {
            // Deposito, P2P, dan usaha: penempatan pertama dihitung satu unit, tambahan menyesuaikan nilainya.
            $q = $d['quantity'] ?? (isset($d['nav']) ? round($d['total'] / $d['nav'], 4) : ($i && $i->current_price > 0 ? round($d['total'] / $i->current_price, 8) : 1));
            $p = $q > 0 ? $d['total'] / $q : 0;
        } else {
            [$q, $p] = [$d['quantity'], $d['price']];
        }
        abort_if($q <= 0, 422);

        return ['quantity' => round((float) $q, 8), 'price' => round((float) $p, 6), 'fee' => (float) ($d['fee'] ?? 0)];
    }

    protected function persist(Model $item, array $data): Model
    {
        if (isset($data['code'])) {
            $data['code'] = mb_strtoupper(trim($data['code']));
            // Nama lengkap harus dijadikan kode: di CoinGecko ada koin lain yang kodenya "bitcoin".
            if (($data['type'] ?? $item->type) === 'crypto') {
                $data['code'] = Labels::CRYPTO[$data['code']] ?? $data['code'];
            }
        }
        if ($item->exists) {
            $data['name'] ??= $item->name;
            $item->fill($data)->save();
            $this->feed->apply($item);

            return $item;
        }
        $trade = ['side' => 'buy', 'date' => $data['date'], 'account_id' => $data['account_id'] ?? null, 'reference' => $data['reference'] ?? null] + $this->amounts($data);
        $about = array_diff_key($data, array_flip(['date', 'account_id', 'reference', 'pieces', 'price', 'quantity', 'total', 'nav', 'fee']));
        $about['name'] ??= match ($data['type']) {
            'gold' => ($data['brand'] === 'other' ? 'Emas' : ($data['brand'] === 'digital' ? 'Tabungan Emas (Tring)' : 'Emas '.trim(explode('(', Labels::GOLD[$data['brand']][0])[0]))).(isset($data['unit_weight']) ? ' '.qty($data['unit_weight'], 4).' gram' : ''),
            default => $data['code'],
        };
        // Barang yang sama cukup satu catatan, dengan pembelian yang bertambah.
        $same = in_array($data['type'], ['gold', 'stock', 'crypto']) ? book()->investments()->where('type', $data['type'])->where('brand', $data['brand'] ?? null)->where('code', $data['code'] ?? null)
            ->where('unit_weight', $data['unit_weight'] ?? null)->where('platform', $data['platform'] ?? null)->when(($data['brand'] ?? '') === 'other', fn ($q) => $q->where('name', $about['name']))->first() : null;
        $item = $same ?? tap($item->fill($about))->save();
        $this->service->trade($item, $trade);

        return $item;
    }

    protected function done(Model $item, string $verb)
    {
        return redirect()->route('investments.show', $item)->with('status', "Investasi $verb.");
    }

    public function price(Request $request, Investment $investment)
    {
        $data = $request->validate(['current_price' => self::money()], [], ['current_price' => 'harga']);
        $price = (float) $data['current_price'];
        $investment->setPrice(today(), $investment->isNominal() && $investment->quantity > 0 ? round($price / $investment->quantity, 6) : $price);
        $investment->update(['price_source' => null]);

        return back()->with('status', 'Nilai terkini diperbarui.');
    }

    /** Ambil harga terbaru untuk semua investasi keluarga. */
    public function refresh()
    {
        abort_unless(config('finance.prices.enabled'), 404);
        $r = $this->feed->run();
        $back = redirect()->route('investments.index');

        return $r['failed']
            ? $back->withErrors(['prices' => 'Harga '.implode(' dan ', $r['failed']).' belum bisa diambil. Harga terakhir tetap dipakai, dan Anda bisa mengisinya sendiri.'])
            : $back->with('status', 'Harga terbaru sudah diambil.');
    }

    public function trade(Request $request, Investment $investment)
    {
        $buy = $request->input('side') === 'buy';
        $base = [
            'side' => ['label' => 'jenis', 'rules' => ['required', 'in:buy,sell']],
            'date' => ['label' => 'Tanggal', 'rules' => ['required', 'date_format:Y-m-d', 'before_or_equal:today']],
            'account_id' => ['label' => 'Rekening', 'rules' => ['nullable', 'uuid', self::owned('accounts')]],
            'reference' => ['label' => 'Nomor', 'rules' => ['nullable', 'string', 'max:80']],
        ];
        $optional = ['nullable', 'numeric', 'min:0', 'max:999999999999999'];
        $fields = match (true) {
            in_array($investment->type, ['deposit', 'p2p']) && ! $buy => ['principal' => ['label' => 'Pokok yang kembali', 'rules' => self::money(true, 1)], 'interest' => ['label' => 'Bunga bersih', 'rules' => $optional], 'loss' => ['label' => 'Pokok yang tidak kembali', 'rules' => $optional]],
            $investment->isNominal() && ! $buy => ['share' => ['label' => 'Bagian yang dijual', 'rules' => ['required', 'numeric', 'gt:0', 'max:100']], 'total' => ['label' => 'Uang yang diterima', 'rules' => self::money(true, 1)]],
            $investment->type === 'gold' && ! $investment->isBar() && ! $request->has('total') => $this->amountFields('stock', null),
            $request->has('price') && ! $request->has('pieces') => $this->amountFields('stock', null),
            default => $this->amountFields($investment->type, $investment->isBar() ? $investment->brand : 'digital'),
        };
        unset($fields['unit_weight']);
        $fields += $base;
        $data = $request->validate(array_map(fn ($f) => $f['rules'], $fields), [], array_map(fn ($f) => mb_strtolower($f['label']), $fields));
        $trade = array_intersect_key($data, $base);

        if (isset($data['principal'])) {
            $gone = $data['principal'] + ($data['loss'] ?? 0);
            $all = $gone >= $investment->costBasis() - 0.5;
            if ($gone > $investment->costBasis() + 0.5) {
                return back()->withInput()->withErrors(['principal' => 'Pokok melebihi sisa pokok '.money($investment->costBasis()).'.']);
            }
            $q = $all ? $investment->quantity : round($gone / $investment->avg_cost, 8);
            if (($data['interest'] ?? 0) > 0 && empty($data['account_id'])) {
                return back()->withInput()->withErrors(['account_id' => 'Pilih rekening tujuan supaya bunganya tercatat.']);
            }
            DB::transaction(function () use ($investment, $trade, $data, $q) {
                $this->service->trade($investment, $trade + ['quantity' => $q, 'price' => round($data['principal'] / $q, 6), 'fee' => 0]);
                if (($data['interest'] ?? 0) > 0) {
                    $this->service->income($investment, ['amount' => $data['interest']] + $trade);
                }
            });

            return back()->with('status', 'Pencairan dicatat.');
        }
        if (isset($data['share'])) {
            $q = round($investment->quantity * $data['share'] / 100, 8);
            $amounts = ['quantity' => $q, 'price' => round($data['total'] / max($q, 1e-8), 6), 'fee' => 0];
        } else {
            $amounts = $this->amounts($data + ($investment->isBar() && isset($data['pieces']) ? ['unit_weight' => $investment->unit_weight] : []), $investment);
        }
        if (! $buy && $amounts['quantity'] > $investment->quantity && $amounts['quantity'] - $investment->quantity < 0.0001) {
            $amounts['quantity'] = $investment->quantity;
        }
        $this->service->trade($investment, $trade + $amounts);

        return back()->with('status', $buy ? 'Pembelian dicatat.' : 'Penjualan dicatat.');
    }

    public function income(Request $request, Investment $investment)
    {
        abort_unless(isset(Labels::YIELD[$investment->type]), 404);
        $this->service->income($investment, $request->validate([
            'amount' => self::money(true, 1), 'date' => ['required', 'date_format:Y-m-d', 'before_or_equal:today'], 'account_id' => ['required', 'uuid', self::owned('accounts')],
        ], [], ['amount' => 'jumlah', 'date' => 'tanggal', 'account_id' => 'rekening']));

        return back()->with('status', Labels::YIELD[$investment->type][0].' dicatat sebagai pemasukan.');
    }

    public function untrade(Investment $investment, InvestmentTrade $trade)
    {
        $this->service->removeTrade($trade);

        return back()->with('status', 'Transaksi investasi dihapus.');
    }
}
