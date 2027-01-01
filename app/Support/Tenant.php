<?php

namespace App\Support;

use App\Models\Account;
use App\Models\Household;
use App\Models\HouseholdMember;
use Closure;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Support\Facades\DB;

/**
 * Keluarga dan pembukuan yang sedang dibuka. Yang dikirim ke database hanya ID pengguna dari sesi login;
 * keluarga, peran, dan izin dibaca ulang dari database di setiap permintaan, tidak pernah dari browser.
 */
class Tenant
{
    public const FAMILY = 'family';

    /** Semua pembukuan yang boleh dilihat, dipakai saat memeriksa saldo dan memilih rekening tujuan. */
    public const ALL = 'all';

    private static ?string $user = null;

    /** Hanya terisi pada proses harian. */
    private static ?string $job = null;

    private static ?HouseholdMember $member = null;

    private static bool $loaded = false;

    /** @var array<string, int>|null */
    private static ?array $levels = null;

    /** FAMILY, ALL, atau ID pemilik pembukuan pribadi. */
    private static string $scope = self::FAMILY;

    /** Beri tahu database siapa yang login. null = tidak ada siapa pun, sehingga semua data tertutup. */
    public static function act(?string $user): void
    {
        DB::select("SELECT set_config('app.user_id', ?, false)", [$user ?? '']);
        self::$user = $user;
        self::forget();
    }

    /** Buang hasil hitungan, misalnya setelah keanggotaan berubah. */
    public static function forget(): void
    {
        self::$member = null;
        self::$loaded = false;
        self::$levels = null;
        self::$scope = self::FAMILY;
    }

    /** Jalankan sebagai pengguna lain lalu kembali. Hanya untuk pendaftaran, data contoh, dan pengujian. */
    public static function as(?string $user, Closure $run): mixed
    {
        [$before, $scope] = [self::$user, self::$scope];
        self::act($user);
        try {
            return $run();
        } finally {
            // Bila transaksinya gagal, database sudah mengembalikan identitas sebelumnya sendiri.
            rescue(fn () => self::act($before), report: false);
            self::$user = $before;
            self::$scope = $scope;
        }
    }

    /** Proses harian: satu keluarga lewat akun database kollaruma_worker, satu pembukuan setiap kali. */
    public static function work(string $household, Closure $run): void
    {
        DB::usingConnection('worker', function () use ($household, $run) {
            DB::select("SELECT set_config('app.household_id', ?, false)", [$household]);
            [$user, self::$user] = [self::$user, null];
            self::forget();
            self::$job = $household;
            try {
                $owners = DB::table('accounts')->whereNotNull('private_to')->distinct()->pluck('private_to');
                foreach ([self::FAMILY, ...$owners] as $scope) {
                    self::in($scope, fn () => $run((new Household)->forceFill(['id' => $household])));
                }
            } finally {
                self::$job = null;
                self::$user = $user;
                self::forget();
                DB::select("SELECT set_config('app.household_id', '', false)");
            }
        });
    }

    public static function userId(): ?string
    {
        return self::$user;
    }

    /** Keanggotaan aktif, atau null bila belum punya keluarga, dinonaktifkan, atau dikeluarkan. */
    public static function member(): ?HouseholdMember
    {
        if (! self::$loaded) {
            self::$member = self::$user ? HouseholdMember::with(['household', 'role'])->where('user_id', self::$user)->where('status', 'active')->first() : null;
            self::$loaded = true;
        }

        return self::$member;
    }

    public static function householdId(): ?string
    {
        return self::$job ?? self::member()?->household_id;
    }

    // ── Pembukuan ────────────────────────────────────────────────────────────

    /** Jalankan dengan pembukuan tertentu lalu kembali. */
    public static function in(string $scope, Closure $run): mixed
    {
        $before = self::$scope;
        self::$scope = $scope;
        try {
            return $run();
        } finally {
            self::$scope = $before;
        }
    }

    public static function scope(): string
    {
        return self::$scope;
    }

    public static function isFamily(): bool
    {
        return self::$scope === self::FAMILY;
    }

    /** Pemilik pembukuan pribadi yang dibuka, atau null untuk pembukuan bersama. */
    public static function privateTo(): ?string
    {
        return in_array(self::$scope, [self::FAMILY, self::ALL]) ? null : self::$scope;
    }

    /**
     * Pembukuan yang boleh dibuka pengguna ini.
     *
     * @return array<string, string> kunci pembukuan => nama
     */
    public static function books(): array
    {
        if (! self::member()) {
            return [];
        }
        $books = self::level('accounts.view') === 2 ? [self::FAMILY => 'Keluarga'] : [];
        // Tanpa izin rekening pribadi, pembukuan ini tetap terbuka selama masih ada isinya.
        if (self::level('private.manage') === 2 || ! $books || self::in(self::$user, fn () => Account::exists())) {
            $books[self::$user] = 'Pribadi';
        }
        if (self::level('children.view') === 2) {
            foreach (HouseholdMember::with('profile')->where('is_child', true)->whereKeyNot(self::member()->id)->orderBy('id')->get() as $m) {
                $books[$m->user_id] = $m->profile?->name ?? 'Anak';
            }
        }

        return $books;
    }

    /** Buka pembukuan pilihan pengguna. Pilihan yang tidak diizinkan diganti dengan yang pertama tersedia. */
    public static function open(?string $scope): void
    {
        $books = self::books();
        self::$scope = $scope !== null && isset($books[$scope]) ? $scope : (string) (array_key_first($books) ?? self::FAMILY);
    }

    /** Akun anak: tampilan sederhana berisi uang saku, transaksi, dan target miliknya. */
    public static function isChild(): bool
    {
        return self::member()?->role?->key === 'child';
    }

    // ── Izin ─────────────────────────────────────────────────────────────────

    /** 2 = semua data bersama, 1 = hanya buatannya sendiri, 0 = ditolak. Dihitung database. */
    public static function level(string $permission): int
    {
        self::$levels ??= self::$user ? array_map(intval(...), DB::table('permissions')->selectRaw('key, app.lvl(key) AS level')->pluck('level', 'key')->all()) : [];

        return self::$levels[$permission] ?? 0;
    }

    /** Boleh melakukan ini pada pembukuan yang terbuka, atau pada $item bila diberikan. Aturannya sama dengan aturan di database. */
    public static function may(string $permission, ?Model $item = null): bool
    {
        $level = self::level($permission);
        [$resource, $action] = explode('.', $permission) + [1 => ''];
        if (! in_array($resource, Access::RESOURCES)) {
            return $level === 2;
        }
        $attributes = $item?->getAttributes() ?? [];
        $book = $item && array_key_exists('private_to', $attributes) ? $attributes['private_to'] : self::privateTo();
        if ($book !== null && $book === self::$user) {
            return $action === 'view' || $level >= 1 || self::level('private.manage') === 2;
        }
        if ($book !== null) {
            return $level === 2 && self::level('children.view') === 2;
        }

        return $level === 2 || ($level === 1 && $action !== 'create' && (! $item || ($attributes['created_by'] ?? null) === self::$user));
    }
}
