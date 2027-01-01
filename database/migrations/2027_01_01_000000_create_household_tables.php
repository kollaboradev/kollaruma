<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public const RESOURCES = ['transactions', 'accounts', 'budgets', 'debts', 'assets', 'goals'];

    public function up(): void
    {
        // Satu keluarga = satu pelanggan = batas pemisahan data.
        Schema::create('households', function (Blueprint $t) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->string('name', 120);
            $t->string('address', 190)->nullable();
            $t->string('city', 80)->nullable();
            $t->string('phone', 30)->nullable();
            // Tanggal mulai pembukuan bersama. Kosong berarti mengikuti transaksi pertama.
            $t->date('opening_date')->nullable();
            // Diisi saat Pemilik meminta penghapusan; data dihapus setelah tanggal ini.
            $t->timestamp('delete_at')->nullable();
            $t->timestamps();
        });
        Schema::create('permissions', function (Blueprint $t) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->string('key', 40)->unique();
            $t->smallInteger('position');
        });
        // Izin bawaan tiap peran. Disalin ke setiap keluarga baru.
        Schema::create('default_role_permissions', function (Blueprint $t) {
            $t->string('role_key', 20);
            $t->string('permission', 40);
            $t->enum('scope', ['all', 'own']);
            $t->primary(['role_key', 'permission']);
            $t->foreign('permission')->references('key')->on('permissions');
        });
        Schema::create('roles', function (Blueprint $t) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->foreignUuid('household_id')->constrained()->cascadeOnDelete();
            $t->string('key', 20)->nullable();
            $t->string('name', 60);
            $t->boolean('is_system')->default(false);
            $t->timestamps();
            $t->unique(['household_id', 'id']);
            $t->unique(['household_id', 'key']);
            $t->unique(['household_id', 'name']);
        });
        Schema::create('role_permissions', function (Blueprint $t) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->foreignUuid('household_id')->constrained()->cascadeOnDelete();
            $t->uuid('role_id');
            $t->foreign(['household_id', 'role_id'])->references(['household_id', 'id'])->on('roles')->cascadeOnDelete();
            $t->foreignUuid('permission_id')->constrained()->cascadeOnDelete();
            $t->enum('scope', ['all', 'own'])->default('all');
            $t->unique(['role_id', 'permission_id']);
            $t->index(['household_id', 'role_id']);
        });
        Schema::create('household_members', function (Blueprint $t) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->foreignUuid('household_id')->constrained()->cascadeOnDelete();
            $t->foreignUuid('user_id')->constrained()->cascadeOnDelete();
            $t->uuid('role_id');
            $t->foreign(['household_id', 'role_id'], 'household_members_role')->references(['household_id', 'id'])->on('roles')->deferrable()->initiallyImmediate();
            $t->enum('relationship', ['husband', 'wife', 'child', 'parent', 'other'])->default('other');
            $t->enum('status', ['active', 'suspended', 'removed'])->default('active');
            // Hanya bernilai benar bila akun ini bergabung lewat undangan anak dan menyetujui pemberitahuannya.
            $t->boolean('is_child')->default(false);
            // Tanggal mulai pembukuan pribadi.
            $t->date('opening_date')->nullable();
            $t->timestamps();
            $t->unique(['household_id', 'user_id']);
        });
        // Satu pengguna hanya aktif di satu keluarga.
        DB::statement("CREATE UNIQUE INDEX one_household_per_user ON household_members (user_id) WHERE status <> 'removed'");
        Schema::create('invitations', function (Blueprint $t) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->foreignUuid('household_id')->constrained()->cascadeOnDelete();
            $t->string('email', 190);
            $t->uuid('role_id');
            $t->foreign(['household_id', 'role_id'])->references(['household_id', 'id'])->on('roles')->cascadeOnDelete();
            $t->enum('relationship', ['husband', 'wife', 'child', 'parent', 'other'])->default('other');
            $t->string('token_hash', 64)->unique();
            $t->timestamp('expires_at');
            $t->timestamp('accepted_at')->nullable();
            $t->timestamp('revoked_at')->nullable();
            // Kapan orang tua menyetujui pembuatan akun anak.
            $t->timestamp('consent_at')->nullable();
            $t->foreignUuid('invited_by')->nullable()->constrained('users')->nullOnDelete();
            $t->index(['household_id', 'email']);
            $t->timestamps();
        });
        Schema::create('audit_logs', function (Blueprint $t) {
            $t->uuid('id')->primary()->default(DB::raw('uuidv7()'));
            $t->foreignUuid('household_id')->constrained()->cascadeOnDelete();
            $t->foreignUuid('actor_id')->nullable()->constrained('users')->nullOnDelete();
            // Terisi berarti menyangkut data pribadi dan hanya terlihat oleh pemiliknya.
            $t->foreignUuid('private_to')->nullable()->constrained('users')->cascadeOnDelete();
            $t->string('action', 40);
            $t->string('target', 190)->nullable();
            $t->timestamp('created_at')->useCurrent();
            $t->index(['household_id', 'created_at']);
        });

        $this->permissions();
    }

    private function permissions(): void
    {
        $crud = ['view', 'create', 'update', 'delete'];
        $keys = [];
        foreach (self::RESOURCES as $r) {
            foreach ($crud as $a) {
                $keys[] = "$r.$a";
            }
        }
        array_push($keys, 'analysis.view', 'data.export', 'members.invite', 'members.manage', 'roles.manage', 'children.view', 'private.manage', 'audit.view', 'household.manage', 'billing.manage');
        foreach ($keys as $i => $key) {
            DB::table('permissions')->insert(['key' => $key, 'position' => $i]);
        }
        $set = function (string $role, array $permissions, string $scope = 'all') {
            foreach ($permissions as $p) {
                DB::table('default_role_permissions')->insert(['role_key' => $role, 'permission' => $p, 'scope' => $scope]);
            }
        };
        $view = array_map(fn ($r) => "$r.view", self::RESOURCES);
        $set('owner', $keys);
        $set('manager', array_diff($keys, ['members.manage', 'roles.manage', 'household.manage', 'billing.manage']));
        $set('member', [...$view, 'transactions.create', 'goals.create', 'analysis.view', 'private.manage']);
        $set('member', ['transactions.update', 'transactions.delete', 'goals.update', 'goals.delete'], 'own');
        // Lingkup "own" pada tambah dan lihat berarti hanya di pembukuannya sendiri.
        $set('child', ['accounts.view', 'transactions.view', 'transactions.create', 'transactions.update', 'transactions.delete', 'goals.view', 'goals.create', 'goals.update', 'goals.delete'], 'own');
        $set('viewer', [...$view, 'analysis.view']);
    }

    public function down(): void
    {
        foreach (['audit_logs', 'invitations', 'household_members', 'role_permissions', 'roles', 'default_role_permissions', 'permissions', 'households'] as $table) {
            Schema::dropIfExists($table);
        }
    }
};
