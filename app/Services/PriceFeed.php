<?php

namespace App\Services;

use App\Models\Investment;
use App\Models\MarketPrice;
use App\Support\Labels;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Facades\Log;
use RuntimeException;
use Throwable;

/**
 * Mengambil harga pasar emas, saham, dan kripto. Yang dikirim ke sumber harga hanya kode saham atau kripto,
 * tidak pernah jumlah kepemilikan. Bila sumbernya gagal, harga terakhir tetap dipakai.
 */
class PriceFeed
{
    /** Perbarui harga investasi di pembukuan yang terbuka. @return array{updated:int, failed:string[]} */
    public function run(): array
    {
        if (! config('finance.prices.enabled')) {
            return ['updated' => 0, 'failed' => []];
        }
        $failed = $this->fetch($this->codes('stock'), $this->codes('crypto'));

        return ['updated' => $this->applyAll(), 'failed' => $failed];
    }

    private function held()
    {
        return Investment::where('auto_price', true)->where('quantity', '>', 0)->whereIn('type', ['gold', 'stock', 'crypto']);
    }

    /** @return string[] kode yang dimiliki di pembukuan yang terbuka */
    public function codes(string $type): array
    {
        return $this->held()->where('type', $type)->whereNotNull('code')->distinct()->pluck('code')->all();
    }

    /** Ambil harga pasar umum. @return string[] sumber yang gagal */
    public function fetch(array $stocks, array $crypto): array
    {
        $failed = [];
        // Harga emas selalu diambil karena juga tampil di formulir pembelian.
        foreach (['emas' => fn () => $this->gold(), 'saham' => fn () => $this->stocks($stocks), 'kripto' => fn () => $this->crypto($crypto)] as $label => $fetch) {
            try {
                $fetch();
            } catch (Throwable $e) {
                Log::warning("Harga $label tidak bisa diambil: ".$e->getMessage());
                $failed[] = $label;
            }
        }

        return $failed;
    }

    public function applyAll(): int
    {
        return $this->held()->get()->filter(fn ($i) => $this->apply($i))->count();
    }

    /** Pasang harga sumber terakhir ke sebuah investasi. */
    public function apply(Investment $i): bool
    {
        if (! $i->auto_price || ! ($q = $this->quote($i))) {
            return false;
        }
        $i->update(['store_price' => $q['store'], 'price_source' => $q['source']]);
        $i->setPrice($q['date'], $q['price']);

        return true;
    }

    /** @return array{price:float, store:?float, source:string, date:Carbon}|null harga per gram, lembar, atau koin */
    public function quote(Investment $i): ?array
    {
        $symbol = $i->type === 'gold' ? (Labels::GOLD[$i->brand][1] ?? null) : $i->code;
        if (! $symbol || ! in_array($i->type, ['gold', 'stock', 'crypto'])) {
            return null;
        }
        $rows = MarketPrice::where('kind', $i->type)->where('symbol', $symbol)->get();
        // Berat yang sedang kosong di sumbernya masih menyimpan harga lama; pakai daftar tanggal terbaru saja.
        $rows = $rows->filter(fn ($r) => $r->date->equalTo($rows->max('date')));
        // Emas batangan: harga untuk berat keping yang sama, atau berat terdekat bila tidak ada.
        $row = $rows->sortBy(fn ($r) => abs(log(max($r->weight, 0.0001) / max((float) $i->unit_weight, 0.0001))))->first();
        if (! $row) {
            return null;
        }
        $per = $i->type === 'gold' ? $row->weight : 1;

        return ['price' => round($row->price / $per, 6), 'store' => $row->store_price ? round($row->store_price / $per, 6) : null, 'source' => $row->source, 'date' => $row->date];
    }

    private function gold(): void
    {
        foreach ([[config('finance.prices.gold_url'), 'Galeri 24'], [config('finance.prices.digital_gold_url'), 'Pegadaian']] as [$url, $source]) {
            if (! $url) {
                continue;
            }
            $rows = Http::timeout(15)->acceptJson()->get($url)->throw()->json('data');
            if (! is_array($rows) || ! $rows) {
                throw new RuntimeException("jawaban $source kosong");
            }
            foreach ($rows as $r) {
                $weight = (float) ($r['weight'] ?? 0);
                $price = (float) ($r['buybackPrice'] ?? 0);
                // Harga per gram di luar kisaran wajar berarti salah satuan atau data rusak.
                if ($weight <= 0 || $price / $weight < 100000 || $price / $weight > 100000000) {
                    continue;
                }
                $symbol = $source === 'Pegadaian' ? 'PEGADAIAN DIGITAL' : (string) ($r['materialType'] ?? '');
                $this->store('gold', $symbol, $weight, $price, (float) ($r['sellPrice'] ?? 0) ?: null, $source, $r['recordedDate'] ?? null);
            }
        }
    }

    private function stocks(array $codes): void
    {
        $failed = [];
        foreach (config('finance.prices.stock_url') ? $codes : [] as $code) {
            try {
                $meta = Http::timeout(10)->withUserAgent('Mozilla/5.0 (compatible)')
                    ->get(rtrim(config('finance.prices.stock_url'), '/')."/$code.JK", ['range' => '1d', 'interval' => '1d'])->throw()->json('chart.result.0.meta');
                $price = (float) ($meta['regularMarketPrice'] ?? 0);
                if ($price <= 0 || ($meta['currency'] ?? '') !== 'IDR') {
                    throw new RuntimeException('harga tidak ditemukan');
                }
                $this->store('stock', $code, 0, $price, null, 'Yahoo Finance', isset($meta['regularMarketTime']) ? Carbon::createFromTimestamp($meta['regularMarketTime'], config('app.timezone'))->toDateString() : null);
            } catch (Throwable $e) {
                $failed[] = "$code ({$e->getMessage()})";
            }
        }
        if ($failed) {
            throw new RuntimeException(implode(', ', $failed));
        }
    }

    private function crypto(array $codes): void
    {
        if (! $codes || ! config('finance.prices.crypto_url')) {
            return;
        }
        $json = Http::timeout(10)->acceptJson()->when(config('finance.prices.coingecko_key'), fn ($h, $key) => $h->withHeaders(['x-cg-demo-api-key' => $key]))
            ->get(config('finance.prices.crypto_url'), ['symbols' => mb_strtolower(implode(',', $codes)), 'vs_currencies' => 'idr', 'include_tokens' => 'top'])->throw()->json();
        $missing = [];
        foreach ($codes as $code) {
            $price = (float) ($json[mb_strtolower($code)]['idr'] ?? 0);
            $price > 0 ? $this->store('crypto', $code, 0, $price, null, 'CoinGecko', null) : $missing[] = $code;
        }
        if ($missing) {
            throw new RuntimeException('tidak ditemukan: '.implode(', ', $missing));
        }
    }

    private function store(string $kind, string $symbol, float $weight, float $price, ?float $store, string $source, ?string $date): void
    {
        $date = $date && strtotime($date) ? min(substr($date, 0, 10), today()->toDateString()) : today()->toDateString();
        MarketPrice::updateOrCreate(['kind' => $kind, 'symbol' => mb_substr($symbol, 0, 40), 'weight' => $weight], ['price' => $price, 'store_price' => $store, 'source' => $source, 'date' => $date]);
    }
}
