<?php

namespace App\Http\Middleware;

use App\Support\Access;
use App\Support\Tenant;
use Closure;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Http\Request;

/** Izin "buatannya sendiri" diperiksa terhadap data yang dibuka. */
class CheckItem
{
    public function handle(Request $request, Closure $next)
    {
        $permission = Access::forRoute($request->route()->getName());
        if (str_ends_with($permission, '.update') || str_ends_with($permission, '.delete')) {
            foreach ($request->route()->parameters() as $item) {
                abort_if($item instanceof Model && ! Tenant::may($permission, $item), 403);
            }
        }

        return $next($request);
    }
}
