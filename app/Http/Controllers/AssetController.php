<?php

namespace App\Http\Controllers;

use App\Models\Asset;
use App\Services\Depreciation;
use App\Services\Ledger;
use App\Support\Labels;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;

class AssetController extends CrudController
{
    protected string $model = Asset::class;

    protected string $route = 'assets';

    protected string $noun = 'Aset';

    protected ?array $spend = [[['cost']]];

    public function __construct(private Depreciation $depreciation, private Ledger $ledger) {}

    public function index()
    {
        $this->depreciation->syncAll(book());

        return view('assets.index', ['assets' => book()->assets()->orderByRaw('sold_at IS NOT NULL')->orderByDesc('current_value')->get()]);
    }

    public function show(string $id)
    {
        $asset = $this->find($id);
        if (! $asset->sold_at) {
            $this->depreciation->sync($asset);
        }

        return view('assets.show', ['asset' => $asset, 'schedule' => $this->depreciation->schedule($asset), 'accounts' => self::accountOptions()]);
    }

    public function sellList()
    {
        return view('sell', ['title' => 'Jual aset', 'back' => 'assets', 'items' => book()->assets()->whereNull('sold_at')->orderBy('name')->get()
            ->map(fn ($a) => (object) ['url' => route('assets.show', $a->id).'?jual=1#jual', 'icon' => Labels::ASSET_ICON[$a->type], 'name' => $a->name, 'detail' => Labels::ASSET[$a->type], 'value' => (float) $a->current_value])]);
    }

    protected function fields(?Model $item): array
    {
        $depreciates = "f.method !== 'none'";

        return [
            'name' => ['label' => 'Nama aset', 'rules' => ['required', 'string', 'max:120']],
            'type' => ['label' => 'Jenis', 'type' => 'select', 'options' => Labels::ASSET, 'default' => 'vehicle', 'rules' => ['required', Rule::in(array_keys(Labels::ASSET))]],
            'acquired_at' => ['label' => 'Tanggal perolehan', 'type' => 'date', 'default' => today()->toDateString(), 'rules' => ['required', 'date_format:Y-m-d', 'before_or_equal:today']],
            'cost' => ['label' => 'Harga beli', 'type' => 'money', 'rules' => self::money(true, 0.01)],
            'method' => ['label' => 'Metode penyusutan', 'type' => 'select', 'options' => Labels::METHOD, 'default' => 'straight_line', 'hint' => 'Garis lurus: nilai turun sama besar tiap bulan. Saldo menurun: turun lebih cepat di awal. Untuk properti pilih tanpa penyusutan.', 'rules' => ['required', Rule::in(array_keys(Labels::METHOD))]],
            'useful_life_months' => ['label' => 'Umur manfaat (bulan)', 'type' => 'number', 'default' => 48, 'show' => $depreciates, 'hint' => '48 bulan = 4 tahun, 96 bulan = 8 tahun', 'rules' => ['nullable', 'required_unless:method,none', 'integer', 'between:1,600']],
            'salvage_value' => ['label' => 'Nilai sisa', 'type' => 'money', 'default' => 0, 'show' => $depreciates, 'hint' => 'Perkiraan harga jual di akhir umur manfaat', 'rules' => ['nullable', 'numeric', 'min:0', 'lte:cost']],
            'account_id' => ['label' => 'Dibayar dari rekening', 'type' => 'select', 'options' => ['' => 'Tidak memotong saldo'] + self::accountOptions($item?->account_id), 'hint' => 'Kosongkan untuk aset yang dibeli sebelum mulai mencatat.', 'rules' => ['nullable', 'uuid', self::owned('accounts')]],
            'note' => ['label' => 'Catatan', 'rules' => ['nullable', 'string', 'max:190']],
        ];
    }

    protected function persist(Model $item, array $data): Model
    {
        $data['salvage_value'] = $data['method'] === 'none' ? 0 : ($data['salvage_value'] ?? 0);
        $data['useful_life_months'] = $data['method'] === 'none' ? null : $data['useful_life_months'];
        $item->fill($data);
        $item->current_value ??= $data['cost'];
        $item->save();
        $this->postLedger($item);
        $this->depreciation->sync($item, rebuild: true);

        return $item;
    }

    private function postLedger(Asset $asset): void
    {
        $asset->ledger()->delete();
        if ($asset->account_id) {
            $this->ledger->post($asset, $asset->household_id, 'capital_out', $asset->account_id, (float) $asset->cost, $asset->acquired_at, "Beli aset: {$asset->name}");
        }
    }

    protected function find(string $id): Model
    {
        $asset = parent::find($id);
        // Aset yang sudah dijual hanya bisa dilihat atau dihapus.
        abort_if($asset->sold_at && request()->routeIs('assets.edit', 'assets.update'), 404);

        return $asset;
    }

    protected function done(Model $item, string $verb)
    {
        return redirect()->route('assets.show', $item)->with('status', "Aset $verb.");
    }

    public function value(Request $request, Asset $asset)
    {
        abort_if($asset->method !== 'none' || $asset->sold_at, 404);
        $data = $request->validate([
            'date' => ['required', 'date_format:Y-m-d', 'before_or_equal:today', 'after_or_equal:'.$asset->acquired_at->toDateString()],
            'value' => self::money(),
        ], [], ['date' => 'tanggal', 'value' => 'nilai']);
        $row = $asset->valuations()->whereDate('date', $data['date'])->first() ?? $asset->valuations()->make(['date' => $data['date']]);
        $row->fill(['value' => $data['value']])->save();
        $this->depreciation->sync($asset);

        return back()->with('status', 'Nilai aset diperbarui.');
    }

    public function sell(Request $request, Asset $asset)
    {
        abort_if($asset->sold_at, 404);
        $data = $request->validate([
            'sold_at' => ['required', 'date_format:Y-m-d', 'before_or_equal:today', 'after_or_equal:'.$asset->acquired_at->toDateString()],
            'sold_price' => self::money(),
            'account_id' => ['nullable', 'uuid', self::owned('accounts')],
        ], [], ['sold_at' => 'tanggal jual', 'sold_price' => 'harga jual', 'account_id' => 'rekening']);
        DB::transaction(function () use ($asset, $data) {
            $asset->update(['sold_at' => $data['sold_at'], 'sold_price' => $data['sold_price']]);
            $this->depreciation->sync($asset, rebuild: true);
            if (! empty($data['account_id'])) {
                $this->ledger->post($asset, $asset->household_id, 'capital_in', $data['account_id'], (float) $data['sold_price'], $asset->sold_at, "Jual aset: {$asset->name}");
            }
        });

        return back()->with('status', 'Penjualan aset dicatat.');
    }
}
