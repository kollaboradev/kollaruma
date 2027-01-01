<?php

/*
 * Kalimat Analisa Keuangan. {nama} diganti angka hasil hitungan, jadi tidak ada angka yang ditulis tangan di sini.
 * formula: rumus, good/watch/bad: arti kondisi, act: tindakan yang disarankan, na: bila tidak berlaku, none: bila datanya belum ada.
 */
return [
    'ratios' => [
        'spending' => [
            'name' => 'Rasio pengeluaran', 'formula' => 'Pengeluaran termasuk cicilan {a} / pemasukan {b}',
            'good' => 'Uang keluar masih di bawah uang masuk dengan jarak yang aman. Anda punya ruang untuk menabung setiap bulan.',
            'watch' => 'Hampir semua pemasukan habis dipakai. Satu pengeluaran mendadak saja bisa membuat bulan itu minus.',
            'bad' => 'Uang yang keluar lebih besar daripada yang masuk. Kekurangannya memakan tabungan atau menambah utang.',
            'act' => 'Kurangi {gap} per bulan, dimulai dari pos yang paling besar.', 'none' => 'Butuh catatan pemasukan rutin dan pengeluaran minimal satu bulan penuh.',
        ],
        'saving' => [
            'name' => 'Rasio tabungan', 'formula' => 'Tabungan {x} + investasi baru {y} = {a} / pemasukan {b}',
            'good' => 'Bagian yang Anda sisihkan sudah kuat. Ini mesin utama yang membuat kekayaan bertumbuh.',
            'watch' => 'Anda sudah menyisihkan uang, tetapi belum cukup cepat untuk mengejar dana darurat dan masa pensiun.',
            'bad' => 'Hampir tidak ada yang tersisa untuk masa depan. Dana darurat dan tujuan keluarga akan sulit bertambah.',
            'act' => 'Tambah {gap} per bulan, pindahkan otomatis di hari gajian.', 'none' => 'Butuh catatan pemasukan rutin dan pengeluaran minimal satu bulan penuh.',
        ],
        'needs' => [
            'name' => 'Rasio kebutuhan pokok', 'formula' => 'Pengeluaran pokok di luar cicilan {a} / pemasukan {b}',
            'good' => 'Biaya hidup dasar masih seimbang dengan pemasukan.',
            'watch' => 'Kebutuhan dasar mulai memakan porsi besar, sehingga ruang untuk menabung menyempit.',
            'bad' => 'Sebagian besar pemasukan habis untuk kebutuhan dasar. Memotong gaya hidup saja tidak akan cukup.',
            'act' => 'Cari penghematan {gap} per bulan dari pos pokok terbesar, atau tambah pemasukan rutin.', 'none' => 'Butuh catatan pemasukan rutin dan pengeluaran minimal satu bulan penuh.',
        ],
        'lifestyle' => [
            'name' => 'Rasio gaya hidup', 'formula' => 'Pengeluaran gaya hidup {a} / pemasukan {b}',
            'good' => 'Pengeluaran untuk kesenangan masih wajar. Tidak perlu dihilangkan, cukup dijaga.',
            'watch' => 'Pengeluaran untuk kesenangan mulai mengambil jatah tabungan.',
            'bad' => 'Terlalu banyak uang habis untuk hal yang bisa ditunda. Di sinilah penghematan paling cepat terasa.',
            'act' => 'Turunkan {gap} per bulan dari pos gaya hidup terbesar.', 'none' => 'Butuh catatan pemasukan rutin dan pengeluaran minimal satu bulan penuh.',
        ],
        'reserve' => [
            'name' => 'Dana darurat', 'formula' => 'Aset lancar {a} / pengeluaran bulanan {b}',
            'good' => 'Kalau pemasukan berhenti hari ini, kebutuhan Anda masih aman selama masa yang disarankan.',
            'watch' => 'Cadangan sudah ada, tetapi belum cukup untuk keadaan sulit yang berkepanjangan.',
            'bad' => 'Cadangan terlalu tipis. Sakit atau kehilangan pekerjaan bisa langsung memaksa Anda berutang.',
            'act' => 'Tambah {gap} secara bertahap di rekening terpisah yang mudah dicairkan.', 'none' => 'Butuh catatan pengeluaran minimal satu bulan penuh.',
        ],
        'current' => [
            'name' => 'Rasio lancar', 'formula' => 'Aset lancar {a} / utang jatuh tempo dalam 12 bulan {b}',
            'good' => 'Uang yang siap pakai cukup untuk menutup semua utang yang jatuh tempo setahun ke depan.',
            'watch' => 'Uang siap pakai pas-pasan untuk utang setahun ke depan. Hampir tidak ada cadangan tersisa.',
            'bad' => 'Uang siap pakai tidak cukup untuk utang yang jatuh tempo setahun ke depan.',
            'act' => 'Tambah aset lancar atau kurangi utang jangka pendek senilai {gap}.', 'na' => 'Tidak ada utang yang jatuh tempo dalam 12 bulan, jadi rasio ini tidak berlaku.',
        ],
        'instalment' => [
            'name' => 'Rasio cicilan', 'formula' => 'Total cicilan {a} / pemasukan {b}',
            'good' => 'Beban cicilan masih dalam batas aman.',
            'watch' => 'Cicilan mulai berat. Hindari menambah cicilan baru sampai ada yang lunas.',
            'bad' => 'Terlalu banyak pemasukan yang sudah menjadi milik kreditur sebelum Anda sempat memakainya.',
            'act' => 'Turunkan cicilan {gap} per bulan dengan melunasi satu utang atau meminta keringanan ke kreditur.',
        ],
        'consumptive' => [
            'name' => 'Rasio cicilan konsumtif', 'formula' => 'Cicilan selain KPR dan utang produktif {a} / pemasukan {b}',
            'good' => 'Cicilan untuk barang dan kebutuhan konsumsi terkendali.',
            'watch' => 'Cicilan konsumtif mulai menggerus uang yang bisa ditabung.',
            'bad' => 'Cicilan konsumtif terlalu berat. Biasanya bunganya juga paling mahal.',
            'act' => 'Turunkan {gap} per bulan, mulai dari utang berbunga paling tinggi.',
        ],
        'housing' => [
            'name' => 'Rasio cicilan rumah', 'formula' => 'Cicilan KPR {a} / pemasukan {b}',
            'good' => 'Cicilan rumah sebanding dengan pemasukan.',
            'watch' => 'Cicilan rumah agak besar dibanding pemasukan. Jaga agar cicilan lain tidak bertambah.',
            'bad' => 'Cicilan rumah terlalu berat untuk pemasukan sekarang.',
            'act' => 'Selisih ke batas sehat {gap} per bulan. Tanyakan pilihan perpanjangan tenor atau penyesuaian bunga ke bank.', 'na' => 'Tidak ada KPR yang tercatat, jadi rasio ini tidak berlaku.',
        ],
        'leverage' => [
            'name' => 'Utang terhadap aset', 'formula' => 'Total utang {a} / total aset {b}',
            'good' => 'Sebagian besar aset benar-benar milik Anda, bukan milik pemberi pinjaman.',
            'watch' => 'Porsi aset yang dibiayai utang cukup besar.',
            'bad' => 'Lebih dari separuh aset dibiayai utang. Posisi ini rapuh bila nilai aset turun.',
            'act' => 'Kurangi utang {gap} atau tahan pinjaman baru sampai porsinya turun.', 'none' => 'Butuh catatan aset. Tambahkan rekening, rumah, kendaraan, atau investasi.',
        ],
        'networth' => [
            'name' => 'Kekayaan bersih', 'formula' => 'Total aset {a} - total utang {b}',
            'info' => 'Ini yang tersisa bila semua aset dijual dan semua utang dilunasi.', 'minus' => 'Utang lebih besar daripada aset. Fokus utama Anda adalah menurunkan utang sampai angka ini kembali positif.',
            'act' => 'Pantau arahnya, bukan hanya angkanya. Kenaikan yang rutin lebih penting daripada lompatan sesaat.', 'none' => 'Butuh catatan aset atau utang.',
        ],
        'invest' => [
            'name' => 'Rasio investasi', 'formula' => 'Aset investasi {a} / kekayaan bersih {b}',
            'good' => 'Sebagian besar kekayaan Anda sudah bekerja menghasilkan pertumbuhan.',
            'watch' => 'Investasi sudah ada, tetapi sebagian besar kekayaan masih diam di aset yang dipakai sendiri.',
            'bad' => 'Baru sedikit kekayaan yang ditempatkan untuk bertumbuh.',
            'young' => 'Di usia {age} tahun, angka ini masih wajar karena waktu bertumbuh masih panjang.', 'old' => 'Di usia {age} tahun, porsi ini sebaiknya sudah lebih besar supaya masa pensiun aman.',
            'act' => 'Selisih ke batas sehat {gap}. Kejar bertahap setelah dana darurat dan utang berbunga tinggi beres.',
            'none' => 'Belum ada investasi yang tercatat. Catat, atau pastikan di data analisa bahwa Anda memang belum punya.', 'na' => 'Kekayaan bersih belum positif, jadi rasio ini belum bermakna.',
        ],
        'freedom' => [
            'name' => 'Kebebasan finansial', 'formula' => 'Pemasukan pasif {a} / pengeluaran bulanan {b}',
            'info' => 'Ini bagian pengeluaran yang sudah ditutup pemasukan tanpa Anda harus bekerja. Saat mencapai 100%, bekerja menjadi pilihan.',
            'act' => 'Masih perlu {gap} pemasukan pasif per bulan untuk mencapai 100%.', 'none' => 'Butuh catatan pengeluaran minimal satu bulan penuh.',
        ],
        'retirement' => [
            'name' => 'Kesiapan pensiun', 'formula' => 'Perkiraan dana saat pensiun {a} / kebutuhan dana pensiun {b}',
            'good' => 'Dengan kebiasaan sekarang, dana pensiun diperkirakan cukup.',
            'watch' => 'Dana pensiun diperkirakan hanya menutup sebagian kebutuhan. Masih bisa dikejar bila dimulai sekarang.',
            'bad' => 'Dengan kebiasaan sekarang, dana pensiun diperkirakan jauh dari cukup.',
            'act' => 'Untuk menutup kekurangan {gap}, perkiraannya perlu tambahan {monthly} per bulan sampai pensiun.', 'none' => 'Isi usia dan target usia pensiun supaya perkiraan ini bisa dihitung.',
        ],
        'premium' => [
            'name' => 'Rasio premi', 'formula' => 'Total premi asuransi {a} / pemasukan {b}',
            'info' => 'Acuannya 5 sampai 10% dari pemasukan. Angka yang lebih rendah tidak otomatis buruk, yang penting perlindungannya cukup.',
            'act' => 'Periksa kecukupan pertanggungan, bukan hanya besar premi.', 'none' => 'Belum ada premi yang tercatat dan data perlindungan belum diisi.',
        ],
        'life' => [
            'name' => 'Kecukupan asuransi jiwa', 'formula' => 'Uang pertanggungan {a} / (pengeluaran setahun x {years} + sisa utang) {b}',
            'good' => 'Kalau terjadi sesuatu pada pencari nafkah, keluarga punya dana yang cukup untuk menyesuaikan diri.',
            'watch' => 'Perlindungan sudah ada, tetapi belum cukup untuk kebutuhan keluarga dan sisa utang.',
            'bad' => 'Orang yang bergantung pada Anda belum terlindungi bila pemasukan Anda berhenti.',
            'act' => 'Tambah uang pertanggungan sekitar {gap}.', 'none' => 'Isi uang pertanggungan asuransi jiwa. Tulis 0 bila memang belum punya.', 'na' => 'Tidak ada orang yang bergantung pada penghasilan Anda, jadi asuransi jiwa belum menjadi keharusan.',
        ],
    ],
    'debt_unknown' => 'Belum ada utang yang tercatat. Catat, atau pastikan di data analisa bahwa Anda memang tidak punya utang.',
    'income_missing' => 'Butuh catatan pemasukan rutin. THR, bonus, dan hadiah tidak dihitung sebagai pemasukan rutin.',

    'cause' => [
        'spending' => 'Beban terbesar adalah {name}, rata-rata {amount} per bulan.', 'needs' => 'Pos pokok terbesar adalah {name}, rata-rata {amount} per bulan.',
        'lifestyle' => 'Pos gaya hidup terbesar adalah {name}, rata-rata {amount} per bulan.', 'instalment' => 'Cicilan terbesar adalah {name}, {amount} per bulan.',
        'debt' => 'Utang terbesar adalah {name}, sisa {amount}.', 'invest' => 'Sebagian besar kekayaan berupa aset yang dipakai sendiri, senilai {amount}.',
        'reserve' => 'Setiap bulan Anda membutuhkan {amount}, dan targetnya {target} bulan.', 'retirement' => 'Investasi baru yang tercatat rata-rata {amount} per bulan.',
        'life' => 'Ada {count} orang yang bergantung pada penghasilan Anda dan sisa utang {amount}.', 'saving' => 'Uang keluar paling banyak untuk {name}, rata-rata {amount} per bulan.',
    ],

    'summary' => [
        'open' => 'Kondisi keuangan Anda {category} dengan skor {score} dari 100.',
        'none' => 'Datanya belum cukup untuk memberi skor.',
        'deficit' => 'Yang paling mendesak: setiap bulan pengeluaran melebihi pemasukan {amount}.',
        'problem' => 'Yang paling perlu dibenahi adalah {name}: {value}, sedangkan batas sehatnya {target}.',
        'fine' => 'Semua rasio yang bisa dihitung sudah berada di batas sehat.',
        'good' => 'Yang sudah baik: {name}.',
        'next' => 'Langkah pertama: {title}.',
        'critical' => 'Kondisi ini berat, tetapi masih bisa diperbaiki. Hubungi kreditur untuk meminta keringanan sebelum menunggak, dan pertimbangkan berkonsultasi dengan perencana keuangan bersertifikat.',
        'partial' => 'Perhitungan baru memakai {months} bulan data, jadi anggap hasilnya sementara.',
    ],

    'difficulty' => ['easy' => 'Mudah', 'medium' => 'Sedang', 'hard' => 'Berat'],

    'steps' => [
        1 => 'Hentikan defisit', 2 => 'Amankan cicilan', 3 => 'Dana darurat awal', 4 => 'Perlindungan dasar',
        5 => 'Utang berbunga tinggi', 6 => 'Dana darurat penuh', 7 => 'Pensiun dan tujuan', 8 => 'Utang berbunga rendah',
    ],

    'missing' => [
        'income' => ['Pemasukan rutin', 'Dasar hampir semua rasio.'], 'expense' => ['Pengeluaran', 'Untuk menghitung dana darurat dan ruang menabung.'],
        'months' => ['Data 3 bulan lengkap', 'Rata-rata menjadi lebih stabil.'], 'age' => ['Usia', 'Untuk perkiraan pensiun dan porsi investasi.'],
        'marital' => ['Status pernikahan', 'Menentukan target dana darurat.'], 'dependants' => ['Jumlah tanggungan', 'Menentukan target dana darurat dan kebutuhan asuransi jiwa.'],
        'income_type' => ['Jenis penghasilan', 'Penghasilan tidak tetap butuh cadangan 3 bulan lebih banyak.'], 'retire_age' => ['Target usia pensiun', 'Untuk menghitung kesiapan pensiun.'],
        'debts' => ['Catatan utang', 'Untuk menghitung beban cicilan dan urutan pelunasan.'], 'debt_detail' => ['Bunga dan cicilan tiap utang', 'Supaya urutan pelunasan tepat.'],
        'invest' => ['Catatan investasi', 'Untuk mengetahui seberapa besar kekayaan yang bertumbuh.'], 'health' => ['BPJS atau asuransi kesehatan', 'Satu kali rawat inap bisa menghabiskan tabungan.'],
        'life' => ['Uang pertanggungan asuransi jiwa', 'Untuk memeriksa apakah keluarga cukup terlindungi.'], 'goals' => ['Tujuan keuangan', 'Supaya setoran bulanannya bisa dihitung.'],
        'classes' => ['Kelompok kategori buatan sendiri', 'Supaya masuk ke kebutuhan pokok atau gaya hidup dengan benar.'],
    ],

    'note' => 'Analisis ini bersifat edukatif dan bukan pengganti nasihat perencana keuangan profesional.',
    'rule' => 'Batas sehat, waspada, dan bahaya adalah patokan umum perencanaan keuangan, bukan aturan baku.',
];
