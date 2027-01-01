<?php

namespace App\Http\Middleware;

use App\Support\Access;
use App\Support\Tenant;
use Closure;
use Illuminate\Http\Request;

/** Keluarga, pembukuan, dan izin untuk halaman ini. Berjalan sebelum data dari alamat (ID di URL) dicari. */
class EnsureHousehold
{
    /** @param string|null $optional terisi untuk halaman akun, yang tetap terbuka tanpa keluarga */
    public function handle(Request $request, Closure $next, ?string $optional = null)
    {
        if ($optional) {
            Tenant::member() && Tenant::open($request->session()->get('book'));

            return $next($request);
        }
        if (! Tenant::member()) {
            return $request->expectsJson() ? abort(403) : redirect()->route('start');
        }
        Tenant::open($request->session()->get('book'));
        $permission = Access::forRoute($request->route()->getName());
        // Rute tanpa izin yang jelas ditolak, bukan dibuka.
        abort_unless($permission && Access::allows($permission), 403);

        return $next($request);
    }
}
