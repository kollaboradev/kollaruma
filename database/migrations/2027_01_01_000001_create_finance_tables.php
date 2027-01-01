<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    /** Setiap data keuangan milik satu keluarga. private_to kosong = Bersama, terisi = Pribadi milik orang itu. */
    private function own(string $table, \Closure $columns, bool $private = true, bool $timestamps = true): void
    {
        Schema::create($table, function (Blueprint $t) use ($columns, $private, $timestamps) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->foreignUuid('household_id')->constrained()->cascadeOnDelete();
            $t->foreignUuid('created_by')->nullable()->constrained('users')->nullOnDelete();
            if ($private) {
                $t->foreignUuid('private_to')->nullable()->constrained('users')->cascadeOnDelete();
            }
            $columns($t);
            if ($timestamps) {
                $t->timestamps();
            }
            $t->unique(['household_id', 'id']);
        });
        if ($private) {
            DB::statement("CREATE INDEX {$table}_private_to_index ON $table (private_to) WHERE private_to IS NOT NULL");
        }
    }

    /** Relasi selalu membawa household_id, jadi tidak mungkin menunjuk data keluarga lain. */
    private function ref(string $table, string $column, string $to, string $onDelete = 'NO ACTION'): void
    {
        $onDelete = $onDelete === 'SET NULL' ? "SET NULL ($column)" : $onDelete;
        DB::statement("ALTER TABLE $table ADD CONSTRAINT {$table}_{$column}_foreign FOREIGN KEY (household_id, $column) REFERENCES $to (household_id, id) ON DELETE $onDelete");
        DB::statement("CREATE INDEX {$table}_{$column}_index ON $table ($column)");
    }

    /** Unik per pembukuan: bersama dan tiap pembukuan pribadi punya daftar sendiri. */
    private function uniquePerBook(string $table, string $columns, string $name): void
    {
        DB::statement("CREATE UNIQUE INDEX {$table}_{$name}_unique ON $table (household_id, private_to, $columns) NULLS NOT DISTINCT");
    }

    public function up(): void
    {
        // Rekening: bank, e-wallet, tunai, tabungan, dan kartu kredit/paylater (saldo negatif = utang).
        $this->own('accounts', function (Blueprint $t) {
            $t->string('name', 80);
            $t->enum('type', ['bank', 'ewallet', 'cash', 'savings', 'credit']);
            $t->string('institution', 80)->nullable();
            // Gambar logo milik pengguna, sudah dikecilkan, disimpan sebagai data URI.
            $t->text('logo')->nullable();
            $t->decimal('opening_balance', 18, 2)->default(0);
            // Pemilik rekening pribadi mengizinkan saldonya ikut total keluarga, tanpa rincian.
            $t->boolean('share_total')->default(false);
            $t->boolean('is_archived')->default(false);
        });
        $this->uniquePerBook('accounts', 'name', 'name');
        // Peruntukan: rumah tangga, pribadi, anak, dan seterusnya.
        $this->own('beneficiaries', function (Blueprint $t) {
            $t->string('name', 80);
            $t->string('icon', 40)->default('user');
            $t->boolean('is_archived')->default(false);
            $t->unique(['household_id', 'name']);
        }, private: false);
        // Kategori sekaligus akun 4-xxxx (pendapatan) dan 5-xxxx (beban) di bagan akun. Dua tingkat: kelompok dan rincian.
        $this->own('categories', function (Blueprint $t) {
            $t->uuid('parent_id')->nullable();
            // Peruntukan bawaan, misalnya kelompok "Anak 1" otomatis untuk Anak 1.
            $t->uuid('beneficiary_id')->nullable();
            $t->enum('type', ['income', 'expense']);
            $t->string('code', 10);
            $t->string('name', 80);
            $t->string('icon', 40)->default('tag');
            // Diisi untuk kategori yang dipakai sistem (bunga, biaya admin).
            $t->string('system_key', 40)->nullable();
            // Kelompok analisa pilihan pengguna. Kosong berarti mengikuti induk atau bawaan.
            $t->string('analysis_class', 12)->nullable();
            $t->boolean('is_archived')->default(false);
            $t->unique(['household_id', 'code']);
            $t->unique(['household_id', 'type', 'parent_id', 'name']);
            $t->unique(['household_id', 'system_key']);
        }, private: false);
        $this->ref('categories', 'parent_id', 'categories');
        $this->ref('categories', 'beneficiary_id', 'beneficiaries', 'SET NULL');
        // Buku besar. capital_in/capital_out = perpindahan nilai (beli aset, investasi, pokok utang),
        // mengubah saldo tetapi bukan pemasukan/pengeluaran.
        $this->own('transactions', function (Blueprint $t) {
            $t->date('date');
            $t->enum('type', ['income', 'expense', 'transfer', 'capital_in', 'capital_out']);
            $t->uuid('account_id');
            $t->uuid('to_account_id')->nullable();
            $t->uuid('category_id')->nullable();
            $t->uuid('beneficiary_id')->nullable();
            $t->decimal('amount', 18, 2);
            $t->string('description', 190)->nullable();
            // Asal transaksi turunan. private_transfer = dua sisi pemindahan antara rekening bersama dan pribadi.
            $t->string('source_type', 30)->nullable();
            $t->uuid('source_id')->nullable();
            $t->index(['household_id', 'date']);
            $t->index(['household_id', 'type', 'date']);
            $t->index(['source_type', 'source_id']);
        });
        $this->ref('transactions', 'account_id', 'accounts');
        $this->ref('transactions', 'to_account_id', 'accounts');
        $this->ref('transactions', 'category_id', 'categories');
        $this->ref('transactions', 'beneficiary_id', 'beneficiaries', 'SET NULL');
        $this->own('budgets', function (Blueprint $t) {
            $t->uuid('category_id');
            $t->date('period');
            $t->decimal('amount', 18, 2);
        });
        $this->ref('budgets', 'category_id', 'categories', 'CASCADE');
        $this->uniquePerBook('budgets', 'category_id, period', 'period');
        $this->own('assets', function (Blueprint $t) {
            $t->string('name', 120);
            $t->enum('type', ['property', 'vehicle', 'equipment', 'electronics', 'personal', 'other']);
            $t->date('acquired_at');
            $t->decimal('cost', 18, 2);
            $t->decimal('salvage_value', 18, 2)->default(0);
            $t->enum('method', ['none', 'straight_line', 'declining_balance'])->default('straight_line');
            $t->smallInteger('useful_life_months')->nullable();
            // Nilai terkini hasil penyusutan otomatis atau penilaian manual.
            $t->decimal('current_value', 18, 2);
            $t->uuid('account_id')->nullable();
            $t->date('sold_at')->nullable();
            $t->decimal('sold_price', 18, 2)->nullable();
            $t->string('note', 190)->nullable();
        });
        $this->ref('assets', 'account_id', 'accounts');
        $this->own('asset_depreciations', function (Blueprint $t) {
            $t->uuid('asset_id');
            $t->smallInteger('sequence');
            $t->date('date');
            $t->decimal('amount', 18, 2);
            $t->decimal('book_value', 18, 2);
            $t->unique(['asset_id', 'sequence']);
        }, private: false, timestamps: false);
        $this->ref('asset_depreciations', 'asset_id', 'assets', 'CASCADE');
        $this->own('asset_valuations', function (Blueprint $t) {
            $t->uuid('asset_id');
            $t->date('date');
            $t->decimal('value', 18, 2);
            $t->unique(['asset_id', 'date']);
        }, private: false);
        $this->ref('asset_valuations', 'asset_id', 'assets', 'CASCADE');
        $this->own('debts', function (Blueprint $t) {
            $t->enum('direction', ['payable', 'receivable']);
            $t->string('name', 120);
            $t->string('counterparty', 120)->nullable();
            $t->enum('type', ['mortgage', 'vehicle', 'business', 'unsecured', 'personal', 'credit_card', 'paylater', 'other', 'online_loan']);
            $t->enum('purpose', ['productive', 'consumptive'])->default('consumptive');
            $t->date('start_date');
            $t->decimal('initial_balance', 18, 2);
            $t->decimal('balance', 18, 2);
            $t->decimal('apr', 7, 3)->default(0);
            $t->decimal('minimum_payment', 18, 2)->default(0);
            $t->smallInteger('due_day')->nullable();
            $t->smallInteger('tenor_months')->nullable();
            $t->uuid('account_id')->nullable();
            $t->string('note', 190)->nullable();
        });
        $this->ref('debts', 'account_id', 'accounts');
        $this->own('debt_payments', function (Blueprint $t) {
            $t->uuid('debt_id');
            $t->uuid('account_id');
            $t->date('date');
            $t->decimal('principal', 18, 2);
            $t->decimal('interest', 18, 2)->default(0);
        }, private: false);
        $this->ref('debt_payments', 'debt_id', 'debts', 'CASCADE');
        $this->ref('debt_payments', 'account_id', 'accounts');
        $this->own('investments', function (Blueprint $t) {
            $t->enum('type', ['stock', 'mutual_fund', 'crypto', 'gold', 'bond', 'deposit', 'p2p', 'business']);
            $t->string('brand', 30)->nullable()->comment('Emas: kunci Labels::GOLD');
            $t->string('code', 20)->nullable()->comment('Kode saham atau kripto');
            $t->decimal('unit_weight', 12, 4)->nullable()->comment('Emas batangan: gram per keping');
            $t->string('kind', 30)->nullable()->comment('Jenis reksa dana');
            $t->string('name', 120);
            $t->string('platform', 120)->nullable();
            $t->string('manager', 120)->nullable()->comment('Manajer investasi');
            $t->decimal('quantity', 24, 8)->default(0);
            $t->decimal('avg_cost', 22, 6)->default(0);
            $t->decimal('current_price', 22, 6)->default(0);
            $t->date('priced_at')->nullable();
            $t->boolean('auto_price')->default(true);
            $t->decimal('store_price', 22, 6)->nullable()->comment('Harga jual toko per unit, sebagai pembanding');
            $t->string('price_source', 60)->nullable();
            $t->decimal('annual_rate', 7, 3)->nullable();
            $t->decimal('tax_rate', 6, 3)->nullable();
            $t->date('maturity_date')->nullable();
            $t->string('rollover', 20)->nullable()->comment('Perpanjangan deposito');
            $t->string('note', 190)->nullable();
        });
        $this->own('investment_trades', function (Blueprint $t) {
            $t->uuid('investment_id');
            $t->uuid('account_id')->nullable();
            $t->enum('side', ['buy', 'sell', 'income']);
            $t->date('date');
            $t->decimal('quantity', 24, 8);
            $t->decimal('price', 22, 6);
            $t->decimal('fee', 18, 2)->default(0);
            $t->decimal('realized_gain', 18, 2)->default(0);
            $t->string('reference', 80)->nullable()->comment('Nomor sertifikat, bilyet, atau order');
        }, private: false);
        $this->ref('investment_trades', 'investment_id', 'investments', 'CASCADE');
        $this->ref('investment_trades', 'account_id', 'accounts');
        // Riwayat harga pasar, dasar untung/rugi belum terealisasi pada tanggal laporan.
        $this->own('investment_prices', function (Blueprint $t) {
            $t->uuid('investment_id');
            $t->date('date');
            $t->decimal('price', 22, 6);
            $t->unique(['investment_id', 'date']);
        }, private: false, timestamps: false);
        $this->ref('investment_prices', 'investment_id', 'investments', 'CASCADE');
        // Target tabungan dan dana darurat. Alokasi hanya penanda, tidak memindahkan saldo.
        $this->own('goals', function (Blueprint $t) {
            $t->enum('type', ['emergency', 'saving']);
            $t->string('name', 120);
            $t->decimal('target_amount', 18, 2);
            $t->date('target_date')->nullable();
        });
        $this->own('goal_entries', function (Blueprint $t) {
            $t->uuid('goal_id');
            $t->date('date');
            $t->decimal('amount', 18, 2);
            $t->string('note', 190)->nullable();
        }, private: false);
        $this->ref('goal_entries', 'goal_id', 'goals', 'CASCADE');
        $this->own('recurring_transactions', function (Blueprint $t) {
            $t->enum('type', ['income', 'expense', 'transfer']);
            $t->uuid('account_id');
            $t->uuid('to_account_id')->nullable();
            $t->uuid('category_id')->nullable();
            $t->uuid('beneficiary_id')->nullable();
            $t->decimal('amount', 18, 2);
            $t->string('description', 190);
            $t->enum('frequency', ['weekly', 'monthly', 'yearly']);
            $t->date('start_date');
            $t->date('next_date');
            $t->date('end_date')->nullable();
            $t->integer('runs')->default(0);
            $t->boolean('is_active')->default(true);
            $t->index(['is_active', 'next_date']);
        });
        $this->ref('recurring_transactions', 'account_id', 'accounts');
        $this->ref('recurring_transactions', 'to_account_id', 'accounts');
        $this->ref('recurring_transactions', 'category_id', 'categories');
        $this->ref('recurring_transactions', 'beneficiary_id', 'beneficiaries', 'SET NULL');
        $this->own('net_worth_snapshots', function (Blueprint $t) {
            $t->date('period');
            foreach (['accounts', 'investments', 'assets', 'receivables', 'debts', 'net_worth'] as $c) {
                $t->decimal($c, 18, 2);
            }
        });
        $this->uniquePerBook('net_worth_snapshots', 'period', 'period');
        // Data diri anggota rumah tangga, termasuk yang tidak punya akun login.
        $this->own('family_members', function (Blueprint $t) {
            $t->uuid('beneficiary_id')->nullable();
            $t->string('name', 120);
            $t->enum('relation', ['husband', 'wife', 'child', 'parent', 'other']);
            $t->date('birth_date')->nullable();
            $t->string('occupation', 120)->nullable();
            $t->string('phone', 30)->nullable();
            $t->string('note', 190)->nullable();
        }, private: false);
        $this->ref('family_members', 'beneficiary_id', 'beneficiaries', 'SET NULL');
        // Akun aset, liabilitas, dan ekuitas buatan sendiri, serta nama pengganti untuk akun bawaan (is_system).
        // Akun pendapatan dan beban ada di tabel categories, rincian kas dan bank di tabel accounts.
        $this->own('ledger_accounts', function (Blueprint $t) {
            $t->string('code', 10);
            $t->string('name', 80);
            $t->string('type', 10);
            $t->string('section', 40);
            $t->string('parent_code', 10)->nullable();
            // Bertanda positif menurut saldo normal: debit untuk aset, kredit untuk liabilitas dan ekuitas.
            $t->decimal('opening_balance', 18, 2)->default(0);
            $t->boolean('is_system')->default(false);
            // Akun bawaan yang dihapus pengguna dari bagan. Muncul lagi bila aplikasi memakainya.
            $t->boolean('is_hidden')->default(false);
        });
        $this->uniquePerBook('ledger_accounts', 'code', 'code');
        // Pembayaran kartu kredit dan paylater. Selisih uang yang dibayar dengan harga belanja menjadi bunga.
        $this->own('credit_payments', function (Blueprint $t) {
            $t->uuid('account_id');
            $t->uuid('from_account_id');
            // Belanja yang dilunasi. Kosong berarti untuk tagihan tertua.
            $t->uuid('transaction_id')->nullable();
            $t->date('date');
            $t->decimal('principal', 18, 2);
            $t->decimal('interest', 18, 2)->default(0);
            $t->string('note', 190)->nullable();
        });
        $this->ref('credit_payments', 'account_id', 'accounts');
        $this->ref('credit_payments', 'from_account_id', 'accounts');
        $this->ref('credit_payments', 'transaction_id', 'transactions', 'SET NULL');
        // Data untuk Analisa Keuangan. Kolom kosong berarti "belum diisi", bukan nol.
        $this->own('financial_profiles', function (Blueprint $t) {
            $t->date('birth_date')->nullable();
            $t->enum('marital', ['single', 'married'])->nullable();
            $t->smallInteger('dependants')->nullable();
            $t->enum('income_type', ['fixed', 'variable'])->nullable();
            $t->smallInteger('retire_age')->nullable();
            $t->enum('health', ['none', 'bpjs', 'private', 'both'])->nullable();
            $t->decimal('life_cover', 18, 2)->nullable();
            // Pernyataan pengguna bahwa utang atau investasi memang tidak ada, bukan lupa dicatat.
            $t->boolean('no_debt')->default(false);
            $t->boolean('no_invest')->default(false);
            // Asumsi pensiun pengganti bawaan config/analysis.php, persen per tahun kecuali years.
            $t->decimal('inflation', 5, 2)->nullable();
            $t->decimal('return_before', 5, 2)->nullable();
            $t->decimal('return_after', 5, 2)->nullable();
            $t->smallInteger('years')->nullable();
            $t->decimal('spending_share', 5, 2)->nullable();
        });
        DB::statement('CREATE UNIQUE INDEX financial_profiles_book_unique ON financial_profiles (household_id, private_to) NULLS NOT DISTINCT');
        // Centang rencana aksi. Kunci berisi jangka dan langkahnya, misalnya 30:starter.
        $this->own('plan_checks', function (Blueprint $t) {
            $t->string('key', 80);
            $t->foreignUuid('done_by')->nullable()->constrained('users')->nullOnDelete();
            $t->timestamp('done_at');
        }, timestamps: false);
        $this->uniquePerBook('plan_checks', 'key', 'key');
        // Harga pasar terakhir dari sumber luar. Data umum, dipakai bersama oleh semua keluarga.
        Schema::create('market_prices', function (Blueprint $t) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->string('kind', 10);
            $t->string('symbol', 40);
            $t->decimal('weight', 12, 4)->default(0);
            $t->decimal('price', 22, 6)->comment('Saham, kripto: harga pasar. Emas: harga jual kembali (buyback)');
            $t->decimal('store_price', 22, 6)->nullable();
            $t->string('source', 60);
            $t->date('date');
            $t->timestamps();
            $t->unique(['kind', 'symbol', 'weight']);
        });
    }

    public function down(): void
    {
        foreach (['market_prices', 'plan_checks', 'financial_profiles', 'credit_payments', 'ledger_accounts', 'family_members', 'net_worth_snapshots', 'recurring_transactions', 'goal_entries', 'goals', 'investment_prices', 'investment_trades', 'investments', 'debt_payments', 'debts', 'asset_valuations', 'asset_depreciations', 'assets', 'budgets', 'transactions', 'categories', 'beneficiaries', 'accounts'] as $table) {
            Schema::dropIfExists($table);
        }
    }
};
