@php
    use App\Support\Labels;
    $mine = old('_form') === ($tx ? 'edit' : 'sheet');
    $v = fn (string $k, $default = null) => $mine ? old($k, $default) : ($tx?->$k ?? $default);
    $state = ['type' => $v('type', 'expense'), 'account' => (string) $v('account_id', ''), 'person' => (string) $v('beneficiary_id', '')];
    $chosen = $categories->firstWhere('id', $v('category_id'));
    $state += ['category' => $chosen?->id, 'group' => $chosen?->parent_id ?? $chosen?->id];
    $date = $mine ? old('date') : ($tx?->date?->toDateString() ?? today()->toDateString());
    $fee = $mine ? old('fee') : ($tx?->type === 'transfer' ? $tx->ledger->first()?->amount : null);
    $p = $tx ? 'edit' : 'new';
    // Saat mengubah, pengaruh catatan lama dikeluarkan dulu dari saldo.
    $effects = [];
    if ($tx) {
        $effects[$tx->account_id] = $tx->type === 'income' ? (float) $tx->amount : -(float) $tx->amount - (float) $tx->ledger->sum('amount');
        if ($tx->to_account_id) $effects[$tx->to_account_id] = (float) $tx->amount;
    }
    $err = fn (string $k) => $mine ? $errors->first($k) : null;
@endphp
<form method="post" action="{{ $tx ? route('transactions.update', $tx) : route('transactions.store') }}" x-data="transaction(@js($state))" @unless ($tx) @tx-type.window="if (type !== $event.detail) { type = $event.detail; pick(null) }" @endunless data-spend="{{ json_encode(['symbol' => config('finance.symbol'), 'balances' => $accounts->mapWithKeys(fn ($a) => [$a->id => [$a->balance - ($effects[$a->id] ?? 0), $a->type === 'credit']]), 'sum' => [['amount'], ['fee']], 'when' => ['type' => ['expense', 'transfer']]]) }}" class="flex flex-col gap-5">
    @csrf
    @if ($tx) @method('put') @endif
    <input type="hidden" name="_form" value="{{ $tx ? 'edit' : 'sheet' }}">

    <fieldset class="grid grid-cols-3 gap-1 rounded-xl bg-raised p-1">
        <legend class="sr-only">Jenis transaksi</legend>
        @foreach (['expense', 'income', 'transfer'] as $t)
            <label class="flex min-h-11 items-center justify-center rounded-lg text-sm font-semibold text-soft has-checked:bg-card has-checked:text-ink has-focus-visible:outline-2 has-focus-visible:outline-accent">
                <input type="radio" name="type" value="{{ $t }}" x-model="type" @change="pick(null)" class="sr-only">{{ Labels::TRANSACTION[$t] }}
            </label>
        @endforeach
    </fieldset>

    <div>
        <label class="label" for="{{ $p }}-amount">Jumlah</label>
        <x-money-input name="amount" id="{{ $p }}-amount" :value="$v('amount')" big required />
        @if ($e = $err('amount'))<p class="error">{{ $e }}</p>@endif
    </div>

    {{-- Pilih kelompok dahulu, lalu rinciannya bila perlu. --}}
    <input type="hidden" name="category_id" :value="category" :disabled="type === 'transfer'">
    @foreach (['expense', 'income'] as $t)
        <fieldset x-show="type === '{{ $t }}'" :disabled="type !== '{{ $t }}'">
            <legend class="label">Kategori</legend>
            <div class="flex flex-wrap gap-2" x-show="!group">
                @foreach ($categories->where('type', $t)->whereNull('parent_id')->whereNull('system_key') as $c)
                    <button type="button" class="pick" @click="pick('{{ $c->id }}', '{{ $c->beneficiary_id }}')"><x-icon :name="$c->icon" size="18" />{{ $c->name }}</button>
                @endforeach
            </div>
            @foreach ($categories->where('type', $t)->whereNull('parent_id') as $c)
                <div x-show="group === '{{ $c->id }}'" x-cloak>
                    <div class="mb-2 flex items-center gap-2"><x-icon :name="$c->icon" size="18" /><span class="flex-1 font-semibold">{{ $c->name }}</span><button type="button" class="min-h-11 px-2 text-sm text-soft underline" @click="pick(null)">Ganti kategori</button></div>
                    <div class="flex flex-wrap gap-2">
                        <button type="button" class="pick" :class="category === '{{ $c->id }}' && 'pick-on'" :aria-pressed="category === '{{ $c->id }}'" @click="category = '{{ $c->id }}'">Umum</button>
                        @foreach ($categories->where('parent_id', $c->id) as $s)
                            <button type="button" class="pick" :class="category === '{{ $s->id }}' && 'pick-on'" :aria-pressed="category === '{{ $s->id }}'" @click="category = '{{ $s->id }}'">{{ $s->name }}</button>
                        @endforeach
                    </div>
                </div>
            @endforeach
            @if ($e = $err('category_id'))<p class="error">{{ $e }}</p>@endif
        </fieldset>
    @endforeach

    <fieldset x-show="type !== 'transfer'" :disabled="type === 'transfer'">
        <legend class="label">Untuk siapa</legend>
        <div class="flex flex-wrap gap-2">
            <label class="pick"><input type="radio" name="beneficiary_id" value="" class="sr-only" x-model="person">Umum</label>
            @foreach ($beneficiaries as $b)
                <label class="pick"><input type="radio" name="beneficiary_id" value="{{ $b->id }}" class="sr-only" x-model="person"><x-icon :name="$b->icon" size="18" />{{ $b->name }}</label>
            @endforeach
        </div>
    </fieldset>

    <div class="grid gap-4 sm:grid-cols-2">
        <div>
            <label class="label" for="{{ $p }}-account" x-text="type === 'transfer' ? 'Dari rekening' : (type === 'income' ? 'Masuk ke' : 'Bayar dari')">Rekening</label>
            <select class="input" id="{{ $p }}-account" name="account_id" x-model="account" required>
                @foreach ($accounts as $a)
                    <option value="{{ $a->id }}">{{ $a->name }}</option>
                @endforeach
            </select>
            <p class="hint" data-left aria-live="polite"></p>
            @if ($accounts->isEmpty())<p class="hint">Belum ada rekening. @allowed('accounts.create')<a class="underline" href="{{ route('accounts.create') }}">Tambah rekening</a>@endallowed</p>@endif
            @if ($e = $err('account_id'))<p class="error">{{ $e }}</p>@endif
        </div>
        <div x-show="type === 'transfer'">
            <label class="label" for="{{ $p }}-to">Ke rekening</label>
            <select class="input" id="{{ $p }}-to" name="to_account_id" :disabled="type !== 'transfer'" required>
                <option value="">Pilih rekening</option>
                @foreach ($accounts as $a)
                    <option value="{{ $a->id }}" :disabled="account === '{{ $a->id }}'" @selected($v('to_account_id') === $a->id)>{{ $a->name }}</option>
                @endforeach
                @foreach ($others as $key => $list)
                    <optgroup label="{{ App\Support\Tenant::books()[$key] === 'Keluarga' ? 'Rekening keluarga' : 'Rekening '.mb_strtolower(App\Support\Tenant::books()[$key]) }}">@foreach ($list as $id => $name)<option value="{{ $id }}" @selected($v('to_account_id') === $id)>{{ $name }}</option>@endforeach</optgroup>
                @endforeach
            </select>
            @if ($e = $err('to_account_id'))<p class="error">{{ $e }}</p>@endif
        </div>
        <div x-show="type === 'transfer'">
            <label class="label" for="{{ $p }}-fee">Biaya admin</label>
            <x-money-input name="fee" id="{{ $p }}-fee" :value="$fee" />
            @if ($e = $err('fee'))<p class="error">{{ $e }}</p>@endif
        </div>
        <div>
            <label class="label" for="{{ $p }}-date">Tanggal</label>
            <input class="input" type="date" id="{{ $p }}-date" name="date" value="{{ $date }}" max="{{ today()->toDateString() }}" required>
            @if ($e = $err('date'))<p class="error">{{ $e }}</p>@endif
        </div>
    </div>
    <div>
        <label class="label" for="{{ $p }}-desc">Keterangan</label>
        <input class="input" id="{{ $p }}-desc" name="description" value="{{ $v('description') }}" maxlength="190" placeholder="Boleh dikosongkan">
        @if ($e = $err('description'))<p class="error">{{ $e }}</p>@endif
    </div>
    <div class="{{ $tx ? '' : 'safe-b sticky bottom-0 -mx-4 bg-card px-4 pt-3 sm:-mx-6 sm:px-6' }}"><button class="btn btn-primary w-full text-base">Simpan</button></div>
</form>
