@extends('layouts.app')
@section('title', $investment->name)
@php
    use App\Support\Labels;
    $i = $investment;
    $nominal = $i->isNominal();
    $bar = $i->isBar();
    $fixed = in_array($i->type, ['deposit', 'p2p']);
    $gain = $i->value() - $i->costBasis();
    $unit = Labels::UNIT[$i->type] ?? '';
    $per = fn ($v) => money($v, abs($v - round($v)) > 0.004 ? 2 : 0);
    $lots = $i->lots();
    $partly = collect($lots)->contains(fn ($l) => $l->sold > 0);
    $sales = $i->trades->where('side', 'sell');
    $yield = Labels::YIELD[$i->type] ?? null;
    $income = $i->trades->where('side', 'income');
    $accrued = $i->accrued();
    $net = $i->annual_rate ? $i->costBasis() * $i->annual_rate / 100 * (1 - ($i->tax_rate ?? 0) / 100) : null;
    $kind = $bar ? 'bar' : ($i->type === 'gold' ? 'weight' : ($nominal ? 'nominal' : $i->type));
    $piece = $bar ? 'Perkiraan saat ini '.money($i->current_price * $i->unit_weight).' per keping' : null;
    $shop = $bar && $i->store_price ? 'Harga toko terakhir '.money($i->store_price * $i->unit_weight).' per keping' : null;
    $history = $i->prices->groupBy(fn ($p) => $p->date->format('Y-m'))->map->last()->take(-24)->values();
    $factor = $nominal ? $i->quantity : 1;
    $failed = $errors->any() ? old('side', old('_act')) : null;
@endphp
@section('content')
<x-page :title="$i->name" :back="route('investments.index')">@if ($i->quantity > 0)<a class="btn btn-primary" href="{{ route('investments.show', $i->id) }}?jual=1#jual">{{ $fixed ? 'Cairkan' : 'Jual' }}</a>@endif @allowed('investments.edit', $i)<a class="btn btn-quiet" href="{{ route('investments.edit', $i->id) }}"><x-icon name="pencil" size="18" />Ubah</a>@endallowed</x-page>
<div class="grid grid-cols-1 items-start gap-4 lg:grid-cols-3">
    <div class="flex min-w-0 flex-col gap-4 lg:col-span-2">
    <section class="card"><p class="text-sm text-soft">Nilai saat ini</p><p class="num mt-1 text-3xl font-bold wrap-anywhere">{{ money($i->value()) }}</p>
        @unless ($fixed)<p class="mt-1 font-semibold"><x-change :gain="$gain" :cost="$i->costBasis()" /> <span class="font-normal text-soft">dari modal {{ money($i->costBasis()) }}</span></p>
            @if (abs($gain) >= 1)<p class="hint">Belum masuk laba rugi karena belum dijual.</p>@endif
        @endunless
        <dl class="mt-5 grid grid-cols-2 gap-4 sm:grid-cols-3">@foreach (array_filter([
            $i->type === 'gold' ? 'Merek' : 'Jenis' => $i->type === 'gold' ? $i->detail() : ($i->kind ? 'Reksa dana '.mb_strtolower(Labels::FUND[$i->kind]) : Labels::INVESTMENT[$i->type]), 'Kode' => $i->code, 'Dimiliki' => $nominal ? null : $i->amountText(),
            'Manajer investasi' => $i->manager, 'Tempat' => $i->platform, 'Modal rata-rata per '.$unit => $nominal ? null : $per($i->avg_cost),
            ($i->type === 'gold' ? 'Harga jual kembali per gram' : ($i->type === 'mutual_fund' ? 'NAB terakhir' : 'Harga terakhir per '.$unit)) => $nominal ? null : $per($i->current_price),
            'Harga toko per gram' => $i->store_price ? $per($i->store_price) : null, 'Harga per tanggal' => $fixed ? null : $i->priced_at?->translatedFormat('j M Y').($i->price_source ? ', '.$i->price_source : ', diisi sendiri'),
            'Bunga per tahun' => $i->annual_rate ? qty($i->annual_rate, 3).'%'.($i->tax_rate ? ', pajak '.qty($i->tax_rate, 3).'%' : '') : null, 'Perkiraan bunga bersih setahun' => $net ? money($net) : null, 'Perkiraan bunga berjalan' => $accrued ? money($accrued) : null,
            'Jatuh tempo' => $i->maturity_date?->translatedFormat('j M Y'), 'Saat jatuh tempo' => $i->rollover ? Labels::ROLLOVER[$i->rollover] : null, 'Hasil yang sudah diterima' => ($r = $i->trades->sum('realized_gain')) != 0 ? money($r) : null, 'Catatan' => $i->note]) as $k => $v)<div><dt class="text-sm text-soft">{{ $k }}</dt><dd class="font-semibold wrap-anywhere">{{ $v }}</dd></div>@endforeach</dl>
        @if ($i->price_source === 'CoinGecko')<p class="hint">Data harga dari <a class="underline" href="https://www.coingecko.com" rel="noopener" target="_blank">CoinGecko</a>.</p>@endif</section>
    <section class="card"><h2 class="mb-1 font-semibold">{{ $fixed ? 'Penempatan' : 'Rincian pembelian' }}</h2>
        @foreach ($lots as $l)
            @php($t = $l->trade)
            <div class="border-t border-line py-3 first-of-type:border-t-0">
                <div class="flex items-start gap-2"><div class="min-w-0 flex-1"><p class="font-semibold">{{ $t->date->translatedFormat('j F Y') }}</p><p class="text-sm text-soft">{{ $nominal ? '' : $i->amountText($t->quantity).', ' }}{{ $t->account ? 'dari '.$t->account->name : 'sudah dimiliki sebelumnya' }}{{ $t->reference ? ', no. '.$t->reference : '' }}{{ $l->sold > 0 ? ', terjual '.($nominal ? 'sebagian' : ($bar ? qty($l->sold / $i->unit_weight, 4).' keping' : qty($l->sold).' '.$unit)) : '' }}</p></div>
                    @allowed('investments.untrade', $i)<x-delete small label="Hapus pembelian" :action="route('investments.untrade', [$i->id, $t->id])" confirm="Hapus dan kembalikan saldo?" />@endallowed</div>
                <dl class="mt-2 grid grid-cols-2 gap-x-4 gap-y-2 text-sm sm:grid-cols-4">
                    @unless ($nominal)<div><dt class="text-soft">Harga beli per {{ $bar ? 'keping' : $unit }}</dt><dd class="font-semibold tabular-nums">{{ $per($t->price * ($bar ? $i->unit_weight : 1)) }}</dd></div>@endunless
                    <div><dt class="text-soft">Total {{ $t->fee > 0 ? 'dan biaya' : 'beli' }}</dt><dd class="font-semibold tabular-nums">{{ money($t->quantity * $t->price + $t->fee) }}</dd></div>
                    @if (! $fixed && $l->quantity > 0)<div><dt class="text-soft">Nilai saat ini</dt><dd class="font-semibold tabular-nums">{{ money($l->value) }}</dd></div><div><dt class="text-soft">Perubahan</dt><dd class="font-semibold"><x-change :gain="$l->gain" :cost="$l->cost" /></dd></div>@elseif ($l->quantity <= 0)<div><dt class="text-soft">Status</dt><dd class="font-semibold">Sudah {{ $fixed ? 'cair' : 'terjual' }}</dd></div>@endif
                </dl></div>
        @endforeach
        @if ($partly && ! $fixed)<p class="hint">Rincian ini menganggap pembelian paling lama terjual lebih dulu. Untung rugi penjualan dihitung dari modal rata-rata.</p>@endif</section>
    @if ($sales->isNotEmpty())<section class="card"><h2 class="mb-1 font-semibold">{{ $fixed ? 'Pencairan' : 'Penjualan' }}</h2>@foreach ($sales as $t)
        <div class="flex items-center gap-3 border-t border-line py-3 first-of-type:border-t-0"><span class="min-w-0 flex-1"><span class="block font-semibold">{{ $t->date->translatedFormat('j F Y') }}</span><span class="block text-sm text-soft">{{ $nominal ? '' : $i->amountText($t->quantity).', ' }}{{ $t->account ? 'masuk '.$t->account->name : 'tidak mengubah saldo' }}</span></span><span class="text-right"><span class="num block font-semibold tabular-nums">{{ money($t->quantity * $t->price - $t->fee) }}</span>@if (abs($t->realized_gain) >= 1)<span class="block text-sm {{ $t->realized_gain >= 0 ? 'text-good' : 'text-bad' }}">{{ $t->realized_gain >= 0 ? 'Untung' : 'Rugi' }} {{ money(abs($t->realized_gain)) }}</span>@endif</span>@allowed('investments.untrade', $i)<x-delete small label="Hapus penjualan" :action="route('investments.untrade', [$i->id, $t->id])" confirm="Hapus dan kembalikan saldo?" />@endallowed</div>
    @endforeach</section>@endif
    @if ($income->isNotEmpty())<section class="card"><h2 class="mb-1 font-semibold">{{ $yield[0] }} yang diterima</h2>@foreach ($income as $t)
        <div class="flex items-center gap-3 border-t border-line py-3 first-of-type:border-t-0"><span class="min-w-0 flex-1"><span class="block font-semibold">{{ $t->date->translatedFormat('j F Y') }}</span><span class="block text-sm text-soft">{{ $t->account?->name }}</span></span><span class="num font-semibold tabular-nums">{{ money($t->realized_gain) }}</span>@allowed('investments.untrade', $i)<x-delete small label="Hapus" :action="route('investments.untrade', [$i->id, $t->id])" confirm="Hapus dan kembalikan saldo?" />@endallowed</div>
    @endforeach</section>@endif
    @if ($history->count() > 2 && ! $fixed)
        <section class="rounded-card p-5" style="background:var(--hero);color:var(--hero-ink)"><h2 class="font-semibold">Riwayat {{ $nominal ? 'nilai' : 'harga per '.$unit }}</h2><div class="mt-4 h-44"><canvas data-chart="{{ json_encode(['kind' => 'line', 'hero' => true, 'symbol' => config('finance.symbol'), 'labels' => $history->map(fn ($p) => $p->date->translatedFormat('M y')), 'series' => [['label' => 'Harga', 'color' => '--lime', 'data' => $history->map(fn ($p) => round($p->price * $factor, 2))]]]) }}" role="img" aria-label="Grafik riwayat harga"></canvas></div>
        <details class="mt-3 text-sm" style="color:var(--hero-soft)"><summary class="inline-flex min-h-8 items-center underline">Lihat angkanya</summary><table class="mt-2 w-full"><tbody>@foreach ($history->reverse() as $p)<tr><td class="py-1">{{ $p->date->translatedFormat('j F Y') }}</td><td class="text-right tabular-nums">{{ $per($p->price * $factor) }}</td></tr>@endforeach</tbody></table></details></section>
    @endif
    </div>
    <div class="flex min-w-0 flex-col gap-4">
        @if ($i->quantity > 0)
        <details class="card" id="jual" @if (request('jual') || $failed === 'sell') open @endif><summary class="font-semibold">{{ $fixed ? 'Cairkan' : 'Jual' }}</summary>
            @allowed('investments.trade', $i)<form method="post" action="{{ route('investments.trade', $i->id) }}" class="mt-4 flex flex-col gap-4" @unless ($fixed) data-gain="{{ json_encode(['symbol' => config('finance.symbol'), 'avg' => $i->avg_cost, 'have' => $i->quantity, 'unit' => $bar ? $i->unit_weight : 1]) }}" @endunless>@csrf<input type="hidden" name="side" value="sell">
                @if ($fixed)
                    <div><label class="label" for="principal">Pokok yang kembali</label><x-money-input name="principal" :value="old('principal', round($i->costBasis()))" /></div>
                    <div><label class="label" for="interest">Bunga bersih yang diterima <span class="font-normal text-soft">(opsional)</span></label><x-money-input name="interest" :value="old('interest')" /><p class="hint">Masuk laba rugi sebagai pemasukan.@if ($accrued) Perkiraan {{ money($accrued) }}.@endif</p></div>
                    @if ($i->type === 'p2p')<div><label class="label" for="loss">Pokok yang tidak kembali <span class="font-normal text-soft">(opsional)</span></label><x-money-input name="loss" :value="old('loss')" /></div>@endif
                @elseif ($nominal)
                    <div><label class="label" for="share">Bagian yang dijual (%)</label><x-money-input name="share" :symbol="false" :value="old('share', 100)" /></div>
                    <div><label class="label" for="stotal">Uang yang diterima</label><x-money-input name="total" id="stotal" :value="old('total')" /></div>
                @else
                    @include('investments.amount', ['kind' => $kind, 'p' => 's', 'sell' => true, 'hint' => $piece])
                    <div><label class="label" for="sfee">Biaya dan pajak <span class="font-normal text-soft">(opsional)</span></label><x-money-input name="fee" id="sfee" :value="old('fee')" /></div>
                @endif
                <p class="hint mt-0" data-result aria-live="polite"></p>
                <div><label class="label" for="sacc">Uang masuk ke</label><select class="input" id="sacc" name="account_id"><option value="">Tidak mengubah saldo</option>@foreach ($accounts as $k => $n)<option value="{{ $k }}" @selected(old('account_id') === $k)>{{ $n }}</option>@endforeach</select></div>
                <div><label class="label" for="sdate">Tanggal</label><input class="input" type="date" id="sdate" name="date" value="{{ old('date', today()->toDateString()) }}" max="{{ today()->toDateString() }}" required></div>
                <button class="btn btn-primary">{{ $fixed ? 'Catat pencairan' : 'Catat penjualan' }}</button></form>@endallowed</details>
        @endif
        @if ($i->type !== 'deposit')
        <details class="card" @if ($failed === 'buy') open @endif><summary class="font-semibold">Beli lagi</summary>
            @allowed('investments.trade', $i)<form method="post" action="{{ route('investments.trade', $i->id) }}" data-spend="{{ spend_spec([['pieces', 'price'], ['quantity', 'price'], ['total'], ['fee']]) }}" class="mt-4 flex flex-col gap-4">@csrf<input type="hidden" name="side" value="buy">
                @include('investments.amount', ['kind' => $kind, 'p' => 'b', 'sell' => false, 'hint' => $shop])
                @unless ($nominal)<div><label class="label" for="bfee">Biaya <span class="font-normal text-soft">(opsional)</span></label><x-money-input name="fee" id="bfee" :value="old('fee')" /></div>@endunless
                @if ($i->type === 'gold')<div><label class="label" for="bref">Nomor seri atau sertifikat <span class="font-normal text-soft">(opsional)</span></label><input class="input" id="bref" name="reference" value="{{ old('reference') }}"></div>@endif
                <div><label class="label" for="bacc">Dibayar dari rekening</label><select class="input" id="bacc" name="account_id"><option value="">Tidak mengubah saldo</option>@foreach ($accounts as $k => $n)<option value="{{ $k }}" @selected(old('account_id') === $k)>{{ $n }}</option>@endforeach</select><p class="hint" data-left aria-live="polite"></p></div>
                <div><label class="label" for="bdate">Tanggal</label><input class="input" type="date" id="bdate" name="date" value="{{ old('date', today()->toDateString()) }}" max="{{ today()->toDateString() }}" required></div>
                <button class="btn btn-primary">Catat pembelian</button></form>@endallowed</details>
        @endif
        @if ($yield)
        <details class="card" @if ($failed === 'income') open @endif><summary class="font-semibold">Catat {{ mb_strtolower($yield[0]) }}</summary>
            @allowed('investments.income', $i)<form method="post" action="{{ route('investments.income', $i->id) }}" class="mt-4 flex flex-col gap-4">@csrf<input type="hidden" name="_act" value="income">
                <div><label class="label" for="amount">Jumlah bersih yang diterima</label><x-money-input name="amount" :value="old('amount')" /></div>
                <div><label class="label" for="iacc">Masuk ke rekening</label><select class="input" id="iacc" name="account_id" required>@foreach ($accounts as $k => $n)<option value="{{ $k }}">{{ $n }}</option>@endforeach</select></div>
                <div><label class="label" for="idate">Tanggal</label><input class="input" type="date" id="idate" name="date" value="{{ old('date', today()->toDateString()) }}" max="{{ today()->toDateString() }}" required></div>
                <button class="btn btn-quiet">Simpan sebagai pemasukan</button></form>@endallowed</details>
        @endif
        @if ($i->quantity > 0 && ! $fixed)
        @allowed('investments.price', $i)<form method="post" action="{{ route('investments.price', $i->id) }}" class="card flex flex-col gap-3">@csrf<h2 class="font-semibold">{{ $i->type === 'mutual_fund' ? 'Perbarui NAB' : 'Perbarui '.($nominal ? 'nilai' : 'harga') }}</h2>
            @if ($i->isQuoted() && $i->auto_price && config('finance.prices.enabled'))<p class="text-sm text-soft">Harga ini diperbarui otomatis. Isian Anda berlaku sampai pembaruan berikutnya.</p>@endif
            <div><label class="label" for="current_price">{{ $nominal ? 'Perkiraan nilai sekarang' : ($i->type === 'gold' ? 'Harga jual kembali per gram' : ($i->type === 'mutual_fund' ? 'NAB per unit terbaru' : 'Harga per '.$unit)) }}</label><x-money-input name="current_price" :value="$nominal ? $i->value() : $i->current_price" /></div><button class="btn btn-quiet">Simpan</button></form>@endallowed
        @endif
    </div>
</div>
@endsection
