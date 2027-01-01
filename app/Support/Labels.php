<?php

namespace App\Support;

/** Label bahasa Indonesia untuk nilai enum di database. */
class Labels
{
    public const ACCOUNT = ['bank' => 'Bank', 'ewallet' => 'E-wallet', 'cash' => 'Tunai', 'savings' => 'Tabungan', 'credit' => 'Kartu kredit / paylater'];

    public const ACCOUNT_ICON = ['bank' => 'landmark', 'ewallet' => 'smartphone', 'cash' => 'banknote', 'savings' => 'piggy-bank', 'credit' => 'credit-card'];

    public const TRANSACTION = ['expense' => 'Pengeluaran', 'income' => 'Pemasukan', 'transfer' => 'Transfer', 'capital_in' => 'Dana masuk', 'capital_out' => 'Dana keluar'];

    public const ASSET = ['property' => 'Properti', 'vehicle' => 'Kendaraan', 'equipment' => 'Peralatan', 'electronics' => 'Elektronik', 'personal' => 'Barang pribadi', 'other' => 'Lainnya'];

    public const ASSET_ICON = ['property' => 'house', 'vehicle' => 'car', 'equipment' => 'wrench', 'electronics' => 'laptop', 'personal' => 'watch', 'other' => 'package'];

    public const METHOD = ['straight_line' => 'Garis lurus', 'declining_balance' => 'Saldo menurun ganda', 'none' => 'Tanpa penyusutan'];

    public const DEBT = ['mortgage' => 'KPR / KPA', 'vehicle' => 'Kredit kendaraan', 'business' => 'Kredit usaha (KUR)', 'unsecured' => 'KTA & pinjaman tunai', 'online_loan' => 'Pinjaman online (pinjol)', 'personal' => 'Pinjaman pribadi', 'credit_card' => 'Kartu kredit', 'paylater' => 'Paylater', 'other' => 'Lainnya'];

    public const DIRECTION = ['payable' => 'Utang saya', 'receivable' => 'Piutang (orang lain berutang)'];

    public const RELATION = ['husband' => 'Suami', 'wife' => 'Istri', 'child' => 'Anak', 'parent' => 'Orang tua', 'other' => 'Lainnya'];

    /** Kelompok data pada checklist izin. */
    public const RESOURCE = ['transactions' => 'Transaksi', 'accounts' => 'Rekening dan kategori', 'budgets' => 'Anggaran', 'debts' => 'Utang dan piutang', 'assets' => 'Aset dan investasi', 'goals' => 'Tujuan keuangan'];

    public const ACTION = ['view' => 'Lihat', 'create' => 'Tambah', 'update' => 'Ubah', 'delete' => 'Hapus'];

    public const PERMISSION = [
        'analysis.view' => 'Lihat analisa keuangan dan laporan', 'data.export' => 'Ekspor data bersama', 'audit.view' => 'Lihat aktivitas semua anggota',
        'private.manage' => 'Punya rekening dan data pribadi', 'children.view' => 'Lihat data anak',
        'members.invite' => 'Undang anggota', 'members.manage' => 'Kelola anggota', 'roles.manage' => 'Kelola peran',
        'household.manage' => 'Ubah data atau hapus keluarga', 'billing.manage' => 'Kelola langganan',
    ];

    public const ROLE_HINT = [
        'owner' => 'Akses penuh, termasuk anggota, peran, dan penghapusan keluarga.', 'manager' => 'Mengelola seluruh data keuangan bersama dan mengundang anggota.',
        'member' => 'Mencatat transaksi, melihat data bersama, dan mengubah buatannya sendiri.', 'child' => 'Hanya melihat dan mencatat uang saku, transaksi, dan target miliknya.', 'viewer' => 'Hanya melihat data bersama.',
    ];

    public const MEMBER_STATUS = ['active' => 'Aktif', 'suspended' => 'Dinonaktifkan', 'removed' => 'Dikeluarkan'];

    /** Pesan bawaan layanan akun => kalimat untuk pengguna. */
    public const STATUS = [
        'password-updated' => 'Kata sandi diganti. Perangkat lain dikeluarkan.', 'verification-link-sent' => 'Tautan verifikasi baru sudah dikirim.', 'two-factor-authentication-enabled' => 'Pindai kodenya untuk menyelesaikan pengaktifan.',
        'two-factor-authentication-confirmed' => 'Verifikasi dua langkah aktif.', 'two-factor-authentication-disabled' => 'Verifikasi dua langkah dimatikan.', 'recovery-codes-generated' => 'Kode cadangan baru dibuat. Kode lama tidak berlaku lagi.',
    ];

    /** Riwayat aktivitas: tabel => sebutan, aksi database => kata kerja. */
    public const AUDIT = [
        'accounts' => 'rekening', 'ledger_accounts' => 'akun', 'recurring_transactions' => 'transaksi rutin', 'credit_payments' => 'pembayaran kartu kredit', 'budgets' => 'anggaran', 'assets' => 'aset', 'investments' => 'investasi',
        'debts' => 'utang/piutang', 'goals' => 'target', 'transactions' => 'transaksi', 'categories' => 'kategori', 'beneficiaries' => 'peruntukan', 'family_members' => 'data diri', 'household_members' => 'anggota', 'roles' => 'peran', 'invitations' => 'undangan',
    ];

    public static function audit(string $action): string
    {
        [$table, $verb] = explode('.', $action) + [1 => ''];
        $special = [
            'data.export' => 'Mengekspor', 'household.delete' => 'Meminta penghapusan', 'household.keep' => 'Membatalkan penghapusan', 'role_permissions.update' => 'Mengubah izin peran',
            'household_members.removed' => 'Mengeluarkan anggota', 'household_members.suspended' => 'Menonaktifkan anggota', 'household_members.active' => 'Mengaktifkan anggota', 'household_members.insert' => 'Bergabung', 'invitations.insert' => 'Mengundang', 'invitations.update' => 'Memperbarui undangan',
        ];

        return $special[$action] ?? (['insert' => 'Menambah', 'update' => 'Mengubah', 'delete' => 'Menghapus'][$verb] ?? $verb).' '.(self::AUDIT[$table] ?? $table);
    }

    /** Kelompok kategori untuk Analisa Keuangan. */
    public const CLASSES = [
        'income' => ['routine' => 'Rutin (gaji, usaha)', 'irregular' => 'Tidak rutin (THR, bonus, hadiah)', 'passive' => 'Pasif (sewa, dividen, bunga)'],
        'expense' => ['needs' => 'Kebutuhan pokok', 'lifestyle' => 'Gaya hidup', 'premium' => 'Premi asuransi', 'social' => 'Sosial dan ibadah', 'other' => 'Lainnya'],
    ];

    public const MARITAL = ['single' => 'Belum menikah', 'married' => 'Menikah'];

    public const INCOME_TYPE = ['fixed' => 'Tetap, misalnya gaji bulanan', 'variable' => 'Tidak tetap, misalnya usaha atau lepas'];

    public const HEALTH = ['bpjs' => 'BPJS Kesehatan', 'private' => 'Asuransi swasta atau kantor', 'both' => 'BPJS dan asuransi tambahan', 'none' => 'Belum punya'];

    public const PURPOSE = ['consumptive' => 'Konsumtif', 'productive' => 'Produktif'];

    public const INVESTMENT = ['stock' => 'Saham', 'mutual_fund' => 'Reksa dana', 'crypto' => 'Kripto', 'gold' => 'Emas', 'bond' => 'Obligasi', 'deposit' => 'Deposito', 'p2p' => 'P2P lending', 'business' => 'Usaha'];

    /** Emas: kunci => [nama, nama di daftar harga Galeri 24]. Tanpa nama daftar berarti harga diisi sendiri. */
    public const GOLD = [
        'galeri24' => ['Galeri 24', 'GALERI 24'], 'antam' => ['Antam (Pegadaian / Galeri 24)', 'ANTAM'], 'antam_other' => ['Antam (butik atau toko lain)', 'ANTAM NON PEGADAIAN'],
        'antam_retro' => ['Antam Retro', 'ANTAM MULIA RETRO'], 'ubs' => ['UBS', 'UBS'], 'lotus' => ['Lotus Archi', 'LOTUS ARCHI'], 'dinar' => ['Dinar Galeri 24', 'DINAR G24'],
        'digital' => ['Tring / Tabungan Emas Pegadaian', 'PEGADAIAN DIGITAL'], 'other' => ['Merek lain atau perhiasan', null],
    ];

    public const GOLD_WEIGHTS = ['0.5', '1', '2', '3', '5', '10', '25', '50', '100', '250', '500', '1000', '1.06', '2.13', '4.25'];

    /** Nama kripto yang sering diketik => kodenya. */
    public const CRYPTO = ['BITCOIN' => 'BTC', 'ETHEREUM' => 'ETH', 'ETHER' => 'ETH', 'TETHER' => 'USDT', 'SOLANA' => 'SOL', 'RIPPLE' => 'XRP', 'BINANCE' => 'BNB', 'CARDANO' => 'ADA', 'DOGECOIN' => 'DOGE', 'TRON' => 'TRX'];

    public const FUND = ['money_market' => 'Pasar uang', 'fixed_income' => 'Pendapatan tetap', 'balanced' => 'Campuran', 'equity' => 'Saham', 'index' => 'Indeks / ETF', 'protected' => 'Terproteksi', 'sharia' => 'Syariah lainnya'];

    public const ROLLOVER = ['none' => 'Tidak diperpanjang', 'principal' => 'Pokok diperpanjang (ARO)', 'all' => 'Pokok dan bunga diperpanjang (ARO+)'];

    public const INVESTMENT_ICON = ['stock' => 'trending-up', 'mutual_fund' => 'chart-pie', 'crypto' => 'layers', 'gold' => 'gem', 'bond' => 'receipt', 'deposit' => 'landmark', 'p2p' => 'hand-coins', 'business' => 'store'];

    /** Sebutan satu unit. Jenis lain dicatat dari nominalnya. */
    public const UNIT = ['stock' => 'lembar', 'mutual_fund' => 'unit', 'crypto' => 'koin', 'gold' => 'gram', 'bond' => 'unit'];

    /** Hasil rutin tiap jenis: [sebutan, kode kategori pemasukan]. */
    public const YIELD = ['stock' => ['Dividen', '4-1401'], 'mutual_fund' => ['Pembagian hasil', '4-1401'], 'bond' => ['Kupon', '4-1403'], 'deposit' => ['Bunga', '4-1402'], 'p2p' => ['Bagi hasil', '4-1404'], 'business' => ['Bagi hasil usaha', '4-1303']];

    public const FREQUENCY = ['weekly' => 'Mingguan', 'monthly' => 'Bulanan', 'yearly' => 'Tahunan'];

    public const ICONS = ['tag', 'utensils', 'shopping-basket', 'car', 'plug', 'house', 'graduation-cap', 'heart-pulse', 'shopping-bag', 'wifi', 'gamepad-2', 'gift', 'shield', 'briefcase', 'store', 'sparkles', 'trending-up', 'percent', 'receipt', 'baby', 'user', 'users', 'heart', 'paw-print', 'plane', 'dumbbell', 'fuel', 'coffee', 'shirt', 'book-open', 'wrench', 'ellipsis'];
}
