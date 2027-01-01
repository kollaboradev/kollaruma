<?php

namespace App\Http\Middleware;

use App\Support\Tenant;
use Closure;
use Illuminate\Http\Request;

/** Setiap permintaan dimulai dan diakhiri tanpa identitas di database, lalu diisi dari sesi login. */
class IdentifyUser
{
    public function handle(Request $request, Closure $next)
    {
        Tenant::act(auth()->hasUser() ? auth()->id() : null);
        // Langkah kedua login: kata sandinya sudah cocok, tinggal kode. Hanya baris akunnya sendiri yang terbuka.
        if ($request->routeIs('two-factor.login*') && ($id = $request->session()->get('login.id'))) {
            Tenant::act($id);
        }
        $response = $next($request);
        if (auth()->hasUser()) {
            // Tombol kembali tidak boleh menampilkan halaman pengguna sebelumnya.
            $response->headers->set('Cache-Control', 'private, no-store, max-age=0');
        }

        return $response;
    }

    public function terminate(): void
    {
        Tenant::act(null);
    }
}
