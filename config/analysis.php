<?php

/*
 * Semua ambang batas, bobot, dan asumsi Analisa Keuangan.
 * Angkanya patokan umum perencanaan keuangan, bukan aturan baku. Silakan sesuaikan.
 *
 * better = low : sehat bila nilai <= good, waspada bila <= watch, selebihnya bahaya.
 * better = high: sehat bila nilai >= good, waspada bila >= watch, selebihnya bahaya.
 */
return [
    // Rata-rata memakai paling banyak sekian bulan terakhir yang lengkap.
    'average_months' => 3,

    'groups' => [
        'cashflow' => ['name' => 'Arus kas dan tabungan', 'weight' => 25],
        'liquidity' => ['name' => 'Likuiditas', 'weight' => 25],
        'debt' => ['name' => 'Utang', 'weight' => 25],
        'wealth' => ['name' => 'Kekayaan dan investasi', 'weight' => 15],
        'protection' => ['name' => 'Proteksi', 'weight' => 10],
    ],

    // scored = false: ditampilkan, tetapi tidak dihitung dalam skor.
    'ratios' => [
        'spending' => ['no' => 1, 'group' => 'cashflow', 'unit' => 'percent', 'better' => 'low', 'good' => 80, 'watch' => 100, 'scored' => true],
        'saving' => ['no' => 2, 'group' => 'cashflow', 'unit' => 'percent', 'better' => 'high', 'good' => 20, 'watch' => 10, 'scored' => true],
        'needs' => ['no' => 3, 'group' => 'cashflow', 'unit' => 'percent', 'better' => 'low', 'good' => 50, 'watch' => 65, 'scored' => true],
        'lifestyle' => ['no' => 4, 'group' => 'cashflow', 'unit' => 'percent', 'better' => 'low', 'good' => 30, 'watch' => 40, 'scored' => true],
        // good dan watch untuk dana darurat adalah persen dari target bulan.
        'reserve' => ['no' => 5, 'group' => 'liquidity', 'unit' => 'months', 'better' => 'high', 'good' => 100, 'watch' => 50, 'scored' => true],
        'current' => ['no' => 6, 'group' => 'liquidity', 'unit' => 'times', 'better' => 'high', 'good' => 1.5, 'watch' => 1, 'scored' => true],
        'instalment' => ['no' => 7, 'group' => 'debt', 'unit' => 'percent', 'better' => 'low', 'good' => 30, 'watch' => 40, 'scored' => true],
        'consumptive' => ['no' => 8, 'group' => 'debt', 'unit' => 'percent', 'better' => 'low', 'good' => 10, 'watch' => 20, 'scored' => true],
        'housing' => ['no' => 9, 'group' => 'debt', 'unit' => 'percent', 'better' => 'low', 'good' => 28, 'watch' => 35, 'scored' => true],
        'leverage' => ['no' => 10, 'group' => 'debt', 'unit' => 'percent', 'better' => 'low', 'good' => 35, 'watch' => 50, 'scored' => true],
        'networth' => ['no' => 11, 'group' => 'wealth', 'unit' => 'money', 'better' => null, 'good' => null, 'watch' => null, 'scored' => false],
        'invest' => ['no' => 12, 'group' => 'wealth', 'unit' => 'percent', 'better' => 'high', 'good' => 50, 'watch' => 25, 'scored' => true],
        'freedom' => ['no' => 13, 'group' => 'wealth', 'unit' => 'percent', 'better' => null, 'good' => 100, 'watch' => null, 'scored' => false],
        'retirement' => ['no' => 14, 'group' => 'wealth', 'unit' => 'percent', 'better' => 'high', 'good' => 100, 'watch' => 60, 'scored' => true],
        // Acuan 5 sampai 10%. Di bawahnya tidak otomatis buruk.
        'premium' => ['no' => 15, 'group' => 'protection', 'unit' => 'percent', 'better' => null, 'good' => 10, 'watch' => 5, 'scored' => false],
        'life' => ['no' => 16, 'group' => 'protection', 'unit' => 'percent', 'better' => 'high', 'good' => 100, 'watch' => 50, 'scored' => true],
    ],

    'points' => ['good' => 100, 'watch' => 50, 'bad' => 0],

    // Batas bawah tiap kategori skor.
    'scores' => [
        ['min' => 80, 'name' => 'Sangat Sehat', 'tone' => 'good'],
        ['min' => 60, 'name' => 'Cukup Sehat', 'tone' => 'good'],
        ['min' => 40, 'name' => 'Perlu Perbaikan', 'tone' => 'watch'],
        ['min' => 0, 'name' => 'Kritis', 'tone' => 'bad'],
    ],

    // Target dana darurat dalam bulan pengeluaran.
    'reserve' => ['single' => 6, 'married' => 9, 'dependants' => 12, 'variable' => 3],

    // Uang pertanggungan ideal = pengeluaran setahun x life_years + sisa utang.
    'life_years' => 10,

    // Asumsi pensiun dalam persen per tahun. Bisa diganti tiap keluarga dari form data analisa.
    'retirement' => ['inflation' => (float) env('FINANCE_INFLATION', 3.5), 'return_before' => 7.0, 'return_after' => 5.0, 'years' => 20, 'spending_share' => 80.0],

    'debt' => [
        // Bunga mulai dari sini, atau jenis berikut, dianggap utang berbunga tinggi.
        'high_apr' => 15,
        'high_types' => ['credit_card', 'paylater', 'online_loan'],
        // Perkiraan untuk rekening kartu kredit dan paylater, yang bunganya tidak dicatat per rekening.
        'credit_apr' => 21,
        'credit_minimum' => 5,
        'due_soon_days' => 7,
        'missed_max' => 3,
        // Bunga perkiraan untuk simulasi menambah cicilan.
        'simulation_apr' => ['consumptive' => 24, 'mortgage' => 9],
    ],

    'advice' => [
        // Penghematan yang masih wajar, persen dari rata-rata kategori.
        'cut' => ['lifestyle' => 30, 'other' => 20, 'needs' => 10],
        'cut_minimum' => 50000,
        'round' => 10000,
        // Porsi uang tersedia untuk dana darurat setelah utang berbunga tinggi selesai. Sisanya untuk tujuan dan pensiun.
        'reserve_share' => 70,
        'goal_share' => 40,
        'invest_share' => 80,
        // Perkiraan iuran JKN kelas III per orang per bulan (2026). Cek tarif terbaru sebelum mendaftar.
        'health_premium' => 42000,
        // Batas anggaran premi asuransi jiwa, persen dari pemasukan.
        'life_budget' => 2,
        // Persen dari sisa uang bulanan yang dipakai satu langkah.
        'difficulty' => ['easy' => 50, 'medium' => 100],
        'top' => 3,
    ],

    /*
     * Kelompok tiap kategori menurut kode akun. Rincian mengikuti induknya kecuali disebut sendiri,
     * dan pilihan pengguna di form kategori selalu didahulukan.
     * Pemasukan: routine, passive, irregular. Pengeluaran: needs, lifestyle, premium, social, other, interest.
     */
    'classes' => [
        '4-1000' => 'routine', '4-1004' => 'irregular', '4-1100' => 'routine', '4-1103' => 'irregular', '4-1200' => 'irregular', '4-1300' => 'routine',
        '4-1400' => 'passive', '4-1500' => 'passive', '4-1600' => 'irregular', '4-1606' => 'passive', '4-1700' => 'passive',
        '5-1000' => 'needs', '5-1100' => 'lifestyle', '5-1200' => 'needs', '5-1300' => 'needs', '5-1400' => 'needs', '5-1500' => 'needs',
        '5-2000' => 'lifestyle', '5-2100' => 'lifestyle', '5-2200' => 'needs', '5-2300' => 'needs', '5-3000' => 'needs', '5-3006' => 'premium',
        '5-3100' => 'needs', '5-3104' => 'premium', '5-3105' => 'premium', '5-3106' => 'premium', '5-3200' => 'social', '5-3300' => 'lifestyle',
        '5-3400' => 'lifestyle', '5-3500' => 'lifestyle', '5-3600' => 'needs', '5-3900' => 'other', '5-4000' => 'interest', '5-4100' => 'other', '5-4200' => 'other',
    ],
];
