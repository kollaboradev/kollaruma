{{-- Isian jumlah dan harga satu jenis investasi. $kind: bar, weight, crypto, stock, bond, mutual_fund, atau nominal. $p: awalan id. --}}
@php
    $two = 'grid grid-cols-2 gap-3';
    $err = fn (string $k) => $errors->first($k);
@endphp
@if ($kind === 'bar')
    <div class="{{ $two }}">
        @if ($pick ?? false)
            <div><label class="label" for="{{ $p }}w">Berat per keping</label><select class="input" id="{{ $p }}w" x-model="weight" @change="custom = weight === ''">@foreach (App\Support\Labels::GOLD_WEIGHTS as $w)<option value="{{ $w }}">{{ qty($w, 2) }} gram</option>@endforeach<option value="">Berat lain</option></select><input type="hidden" name="unit_weight" :value="weight" :disabled="custom"></div>
        @endif
        <div><label class="label" for="{{ $p }}pieces">Jumlah keping</label><input class="input" id="{{ $p }}pieces" name="pieces" type="number" inputmode="numeric" min="1" step="1" value="{{ old('pieces', 1) }}" required></div>
    </div>
    @if ($pick ?? false)<template x-if="custom"><div><label class="label" for="{{ $p }}wo">Berat per keping (gram)</label><x-money-input name="unit_weight" :id="$p.'wo'" :symbol="false" /></div></template>@endif
    <div><label class="label" for="{{ $p }}price">Harga {{ $sell ?? false ? 'jual' : 'beli' }} per keping</label><x-money-input name="price" :id="$p.'price'" :value="old('price')" />@if ($err('price'))<p class="error">{{ $err('price') }}</p>@endif
        @if ($pick ?? false)<p class="hint" x-show="quote" x-text="quote"></p>@elseif ($hint ?? null)<p class="hint">{{ $hint }}</p>@endif</div>
@elseif ($kind === 'stock' || $kind === 'bond')
    <div><label class="label" for="{{ $p }}quantity">{{ $kind === 'stock' ? 'Jumlah lembar' : 'Jumlah unit' }}</label><x-money-input name="quantity" :id="$p.'quantity'" :symbol="false" :value="old('quantity')" /><p class="hint">{{ $kind === 'stock' ? '1 lot = 100 lembar' : 'SBN ritel: 1 unit = Rp1.000.000' }}</p></div>
    <div><label class="label" for="{{ $p }}price">Harga {{ $sell ?? false ? 'jual' : 'beli' }} per {{ $kind === 'stock' ? 'lembar' : 'unit' }}</label><x-money-input name="price" :id="$p.'price'" :value="old('price')" /></div>
@elseif ($kind === 'mutual_fund')
    <div><label class="label" for="{{ $p }}total">{{ $sell ?? false ? 'Uang yang diterima' : 'Jumlah pembelian' }}</label><x-money-input name="total" :id="$p.'total'" :value="old('total')" /></div>
    <div><label class="label" for="{{ $p }}nav">NAB per unit saat {{ $sell ?? false ? 'jual' : 'beli' }}</label><x-money-input name="nav" :id="$p.'nav'" :value="old('nav')" /><p class="hint">Jumlah unit dihitung otomatis.</p></div>
@elseif ($kind === 'nominal')
    <div><label class="label" for="{{ $p }}total">Nominal penempatan</label><x-money-input name="total" :id="$p.'total'" :value="old('total')" /></div>
@else
    <div><label class="label" for="{{ $p }}quantity">{{ $kind === 'weight' ? 'Jumlah gram' : 'Jumlah koin' }}</label><x-money-input name="quantity" :id="$p.'quantity'" :symbol="false" :value="old('quantity')" /></div>
    <div><label class="label" for="{{ $p }}total">{{ $sell ?? false ? 'Uang yang diterima' : 'Total pembayaran' }}</label><x-money-input name="total" :id="$p.'total'" :value="old('total')" /></div>
@endif
