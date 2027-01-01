<?php

namespace App\Services;

use App\Models\Category;
use App\Models\Household;

/** Bagan akun dan isi awal untuk pengguna baru: keluarga dengan suami, istri, dan dua anak. */
class Defaults
{
    public const SYSTEM_CATEGORIES = [
        'interest_income' => ['income', '4-1700', 'Bunga piutang', 'percent'],
        'debt_interest' => ['expense', '5-4000', 'Bunga utang', 'percent'],
        'admin_fee' => ['expense', '5-4100', 'Biaya admin', 'receipt'],
        'paylater_interest' => ['expense', '5-4200', 'Bunga paylater & kartu kredit', 'credit-card'],
    ];

    private const BENEFICIARIES = [
        'Rumah tangga' => 'house', 'Pribadi' => 'user', 'Istri' => 'heart', 'Anak 1' => 'baby', 'Anak 2' => 'baby', 'Orang tua' => 'users',
    ];

    private const CHILD = [
        'Uang sekolah (SPP)', 'Uang pangkal & daftar ulang', 'Buku & alat tulis', 'Seragam & sepatu', 'Les & ekstrakurikuler', 'Uang saku & bekal',
        'Antar jemput', 'Pengasuh & daycare', 'Popok & susu', 'Kesehatan & imunisasi', 'Pakaian', 'Mainan & hiburan', 'Ulang tahun & hadiah', 'Kebutuhan lain',
    ];

    /** kode => [nama, ikon, rincian, peruntukan] */
    private const INCOME = [
        '4-1000' => ['Gaji', 'briefcase', ['Gaji pokok', 'Tunjangan', 'Lembur', 'Uang makan & transport']],
        '4-1100' => ['Penghasilan istri', 'heart', ['Gaji istri', 'Usaha istri', 'Bonus istri'], 'Istri'],
        '4-1200' => ['Bonus & THR', 'sparkles', ['THR', 'Bonus tahunan', 'Insentif & komisi']],
        '4-1300' => ['Usaha', 'store', ['Penjualan', 'Proyek & jasa lepas', 'Bagi hasil usaha']],
        '4-1400' => ['Hasil investasi', 'trending-up', ['Dividen', 'Bunga tabungan & deposito', 'Kupon obligasi', 'Bagi hasil P2P']],
        '4-1500' => ['Pendapatan sewa', 'house', ['Sewa rumah & kos', 'Sewa kendaraan']],
        '4-1600' => ['Pemasukan lain', 'gift', ['Hadiah & pemberian', 'Cashback & poin', 'Pengembalian pajak', 'Penjualan barang bekas', 'Klaim asuransi', 'Pensiun', 'Beasiswa & bantuan', 'Warisan']],
    ];

    private const EXPENSE = [
        '5-1000' => ['Belanja dapur', 'shopping-basket', ['Beras & bahan pokok', 'Lauk, sayur & buah', 'Bumbu & minyak goreng', 'Susu, telur & sarapan', 'Air minum galon', 'Gas elpiji']],
        '5-1100' => ['Makan & minum', 'utensils', ['Makan di luar', 'Pesan antar', 'Kopi & camilan']],
        '5-1200' => ['Tagihan & utilitas', 'plug', ['Listrik', 'Air PDAM', 'Iuran kebersihan & keamanan', 'Iuran RT/RW']],
        '5-1300' => ['Internet & langganan', 'wifi', ['Internet rumah', 'Pulsa & paket data', 'Streaming & musik', 'Aplikasi & penyimpanan awan']],
        '5-1400' => ['Tempat tinggal', 'house', ['Sewa rumah', 'Perbaikan & renovasi', 'Perabot & peralatan rumah', 'Perlengkapan kebersihan', 'Asisten rumah tangga']],
        '5-1500' => ['Transportasi', 'car', ['Bensin', 'Parkir & tol', 'Servis & suku cadang', 'Ojek & taksi online', 'Angkutan umum', 'Cuci kendaraan']],
        '5-2000' => ['Suami', 'user', ['Uang saku suami', 'Pakaian & sepatu', 'Perawatan diri', 'Hobi & olahraga', 'Pengembangan diri'], 'Pribadi'],
        '5-2100' => ['Istri', 'heart', ['Uang belanja istri', 'Pakaian & aksesori', 'Kosmetik & perawatan diri', 'Hobi & olahraga', 'Arisan & kegiatan sosial', 'Pengembangan diri', 'Kesehatan wanita'], 'Istri'],
        '5-2200' => ['Anak 1', 'baby', self::CHILD, 'Anak 1'],
        '5-2300' => ['Anak 2', 'baby', self::CHILD, 'Anak 2'],
        '5-3000' => ['Kesehatan', 'heart-pulse', ['Dokter & klinik', 'Obat & vitamin', 'Rawat inap', 'Gigi & mata', 'Laboratorium', 'Iuran BPJS Kesehatan']],
        '5-3100' => ['Pajak & asuransi', 'shield', ['PBB', 'Pajak kendaraan', 'Pajak penghasilan', 'Asuransi jiwa', 'Asuransi kesehatan', 'Asuransi kendaraan & rumah']],
        '5-3200' => ['Keluarga & sosial', 'gift', ['Bantuan orang tua', 'Bantuan keluarga lain', 'Zakat', 'Infak & sedekah', 'Kado & kondangan', 'Kurban & hari raya']],
        '5-3300' => ['Hiburan & liburan', 'gamepad-2', ['Rekreasi keluarga', 'Liburan & hotel', 'Mudik', 'Bioskop & acara']],
        '5-3400' => ['Belanja pribadi', 'shopping-bag', ['Elektronik & gawai', 'Belanja online']],
        '5-3500' => ['Hewan peliharaan', 'paw-print', ['Makanan hewan', 'Dokter & vaksin hewan', 'Perlengkapan hewan']],
        '5-3600' => ['Keperluan kerja', 'briefcase', ['Alat & perlengkapan kerja', 'Perjalanan kerja', 'Pelatihan & sertifikasi']],
        '5-3900' => ['Lainnya', 'ellipsis', ['Administrasi & dokumen', 'Denda', 'Kehilangan', 'Tidak terduga']],
    ];

    public function create(Household $home): void
    {
        $for = [];
        foreach (self::BENEFICIARIES as $name => $icon) {
            $for[$name] = $home->beneficiaries()->create(compact('name', 'icon'))->id;
        }
        $rows = [];
        foreach (['income' => self::INCOME, 'expense' => self::EXPENSE] as $type => $groups) {
            foreach ($groups as $code => $g) {
                $shared = ['household_id' => $home->id, 'type' => $type, 'icon' => $g[1], 'beneficiary_id' => isset($g[3]) ? $for[$g[3]] : null];
                $parent = Category::create($shared + ['code' => $code, 'name' => $g[0]]);
                foreach ($g[2] as $i => $name) {
                    $rows[] = $shared + ['parent_id' => $parent->id, 'code' => substr($code, 0, 2).((int) substr($code, 2) + $i + 1), 'name' => $name, 'created_at' => now(), 'updated_at' => now()];
                }
            }
        }
        Category::insert($rows);
        foreach (self::SYSTEM_CATEGORIES as $key => [$type, $code, $name, $icon]) {
            Category::create(['household_id' => $home->id, 'type' => $type, 'code' => $code, 'name' => $name, 'icon' => $icon, 'system_key' => $key]);
        }
        $home->accounts()->create(['name' => 'Dompet tunai', 'type' => 'cash']);
    }
}
