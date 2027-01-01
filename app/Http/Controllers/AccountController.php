<?php

namespace App\Http\Controllers;

use App\Models\Account;
use App\Models\CreditPayment;
use App\Services\Ledger;
use App\Support\Labels;
use App\Support\Tenant;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Validation\Rule;

class AccountController extends CrudController
{
    protected string $model = Account::class;

    protected string $route = 'accounts';

    protected string $noun = 'Rekening';

    public function index(Ledger $ledger)
    {
        session()->forget('from_coa');

        return view('accounts', ['accounts' => $ledger->accounts(book(), true)]);
    }

    protected function home(): string
    {
        return session('from_coa') ? route('coa.index') : parent::home();
    }

    protected function fields(?Model $item): array
    {
        // Pilihan ini hanya saat membuat: rekening bersama tidak bisa diubah menjadi pribadi, begitu juga sebaliknya.
        $books = $item ? [] : array_filter(Tenant::books(), fn ($name, $key) => Tenant::in($key, fn () => Tenant::may('accounts.create')), ARRAY_FILTER_USE_BOTH);
        $label = fn (string $key, string $name) => match ($key) { Tenant::FAMILY => 'Bersama, terlihat oleh keluarga', Tenant::userId() => Tenant::isChild() ? 'Milik saya' : 'Pribadi, hanya saya yang melihat', default => "Milik $name" };
        $mine = $item ? $item->private_to === Tenant::userId() : isset($books[Tenant::userId()]);

        return array_filter([
            'book' => count($books) > 1 ? ['label' => 'Kepemilikan', 'type' => 'select', 'options' => collect($books)->map(fn ($n, $k) => $label($k, $n))->all(), 'default' => Tenant::scope(), 'hint' => 'Tidak bisa diubah setelah rekening dibuat. Transaksi mengikuti rekeningnya.', 'rules' => ['sometimes', 'required', Rule::in(array_keys($books))]] : null,
            'share_total' => $mine && ! Tenant::isChild() ? ['label' => 'Izinkan saldonya masuk total keluarga', 'type' => 'checkbox', 'show' => count($books) > 1 ? "f.book === '".Tenant::userId()."'" : 'true', 'hint' => 'Keluarga hanya melihat jumlah totalnya, tanpa nama rekening dan transaksinya.', 'rules' => ['boolean']] : null,
            'type' => ['label' => 'Jenis', 'type' => 'select', 'options' => Labels::ACCOUNT, 'default' => array_key_exists((string) request('type'), Labels::ACCOUNT) ? request('type') : 'bank', 'rules' => ['required', Rule::in(array_keys(Labels::ACCOUNT))]],
            'institution' => ['label' => 'Bank atau penyedia', 'type' => 'provider', 'names' => book()->accounts()->whereKeyNot($item?->id)->pluck('name')->all(), 'rules' => ['nullable', 'string', 'max:80']],
            'logo' => ['label' => 'Logo', 'type' => 'logo', 'rules' => ['nullable', 'string', 'max:60000', self::image(...)]],
            'name' => ['label' => 'Nama rekening', 'hint' => 'Misalnya: BCA utama, GoPay, Dompet tunai', 'rules' => ['required', 'string', 'max:80', Rule::unique('accounts')->where('household_id', book()->id)->where('private_to', $item ? $item->private_to : self::chosen()[0])->ignore($item)]],
            'opening_balance' => ['label' => 'Saldo awal', 'type' => 'money', 'default' => 0, 'hint' => 'Saldo sebelum mulai mencatat di sini. Untuk kartu kredit atau paylater, isi jumlah tagihan yang belum dibayar.', 'rules' => ['required', 'numeric', 'between:-999999999999999,999999999999999']],
            'is_archived' => ['label' => 'Arsipkan rekening', 'type' => 'checkbox', 'hint' => 'Rekening tidak muncul lagi saat mencatat, riwayatnya tetap ada.', 'rules' => ['boolean']],
        ]);
    }

    /** Pembukuan yang dipilih pada formulir: [private_to, kunci pembukuan]. */
    private static function chosen(): array
    {
        $key = is_string(request('book')) && isset(Tenant::books()[request('book')]) ? request('book') : Tenant::scope();

        return [$key === Tenant::FAMILY ? null : $key, $key];
    }

    /** Logo dikecilkan di browser lalu dikirim sebagai data URI. Yang diterima hanya gambar PNG, JPEG, atau WebP yang utuh. */
    public static function image(string $attribute, mixed $value, \Closure $fail): void
    {
        $data = preg_match('~^data:image/(?:png|jpeg|webp);base64,([A-Za-z0-9+/]+={0,2})$~D', (string) $value, $m) ? base64_decode($m[1], true) : false;
        $info = $data ? @getimagesizefromstring($data) : false;
        if (! $info || ! in_array($info[2], [IMAGETYPE_PNG, IMAGETYPE_JPEG, IMAGETYPE_WEBP], true) || max($info[0], $info[1]) > 512) {
            $fail('Gambar logo tidak bisa dibaca. Pilih berkas PNG, JPG, atau WebP.');
        }
    }

    /** Tagihan kartu kredit dan paylater ditampilkan positif, disimpan sebagai saldo minus. */
    protected function form(?Model $item)
    {
        if ($item?->type === 'credit') {
            $item->opening_balance = 0.0 - (float) $item->opening_balance;
        }

        return parent::form($item);
    }

    protected function persist(Model $item, array $data): Model
    {
        if ($data['type'] === 'cash') {
            $data['institution'] = $data['logo'] = null;
        }
        if ($data['type'] === 'credit') {
            $data['opening_balance'] = 0.0 - (float) $data['opening_balance'];
        }

        unset($data['book']);
        if (! $item->exists) {
            [$item->private_to, $key] = self::chosen();
            session(['book' => $key]);
        }
        if (isset($data['share_total']) && $item->private_to !== Tenant::userId()) {
            unset($data['share_total']);
        }

        return parent::persist($item, $data);
    }

    protected function blocked(Model $item): ?string
    {
        $used = $item->transactions()->exists()
            || book()->transactions()->where('to_account_id', $item->id)->exists()
            || CreditPayment::where('account_id', $item->id)->orWhere('from_account_id', $item->id)->exists()
            || book()->recurring()->where(fn ($q) => $q->where('account_id', $item->id)->orWhere('to_account_id', $item->id))->exists();

        // Rekening bisa juga menjadi sumber atau tujuan jual beli aset dan investasi, cicilan utang, dan pemindahan dana.
        return $used ? 'Rekening ini sudah dipakai di transaksi, jadi tidak bisa dihapus. Centang Arsipkan rekening di atas supaya tidak tampil lagi dan riwayatnya tetap utuh.' : null;
    }
}
