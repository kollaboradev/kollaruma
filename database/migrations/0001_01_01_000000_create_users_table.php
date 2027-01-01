<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        // Akun login saja. Nama dan foto ada di profiles, data keuangan milik keluarga.
        Schema::create('users', function (Blueprint $t) {
            $t->uuid('id')->primary();
            $t->string('email', 190)->unique();
            $t->timestamp('email_verified_at')->nullable();
            $t->string('password');
            $t->text('two_factor_secret')->nullable();
            $t->text('two_factor_recovery_codes')->nullable();
            $t->timestamp('two_factor_confirmed_at')->nullable();
            $t->rememberToken();
            $t->timestamps();
        });
        Schema::create('profiles', function (Blueprint $t) {
            $t->uuid('id')->primary();
            $t->foreign('id')->references('id')->on('users')->cascadeOnDelete();
            $t->string('full_name', 120)->nullable();
            $t->string('nickname', 40)->nullable();
            // Foto kecil sebagai data URI, jadi tidak ada berkas yang bisa dibuka lewat alamat langsung.
            $t->text('avatar_url')->nullable();
            $t->timestamps();
        });
        Schema::create('password_reset_tokens', function (Blueprint $t) {
            $t->string('email')->primary();
            $t->string('token');
            $t->timestamp('created_at')->nullable();
        });
        Schema::create('sessions', function (Blueprint $t) {
            $t->string('id')->primary();
            $t->uuid('user_id')->nullable()->index();
            $t->string('ip_address', 45)->nullable();
            $t->text('user_agent')->nullable();
            $t->longText('payload');
            $t->integer('last_activity')->index();
        });
    }

    public function down(): void
    {
        foreach (['sessions', 'password_reset_tokens', 'profiles', 'users'] as $table) {
            Schema::dropIfExists($table);
        }
    }
};
