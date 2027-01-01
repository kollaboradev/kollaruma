<?php

use App\Http\Middleware\CheckItem;
use App\Http\Middleware\EnsureHousehold;
use App\Http\Middleware\IdentifyUser;
use Illuminate\Auth\Middleware\EnsureEmailIsVerified;
use Illuminate\Contracts\Auth\Middleware\AuthenticatesRequests;
use Illuminate\Database\QueryException;
use Illuminate\Foundation\Application;
use Illuminate\Foundation\Configuration\Exceptions;
use Illuminate\Foundation\Configuration\Middleware;
use Illuminate\Http\Request;
use Illuminate\Routing\Middleware\SubstituteBindings;
use Illuminate\Support\Facades\Log;
use Symfony\Component\HttpKernel\Exception\HttpException;

return Application::configure(basePath: dirname(__DIR__))
    ->withRouting(
        web: __DIR__.'/../routes/web.php',
        commands: __DIR__.'/../routes/console.php',
        health: '/up',
    )
    ->withMiddleware(function (Middleware $middleware): void {
        $middleware->web(append: [IdentifyUser::class]);
        $middleware->alias(['household' => EnsureHousehold::class, 'item' => CheckItem::class]);
        // Identitas diisi sebelum pemeriksaan login, dan pembukuan dipilih sebelum ID di alamat dicari.
        $middleware->prependToPriorityList(before: AuthenticatesRequests::class, prepend: IdentifyUser::class);
        $middleware->prependToPriorityList(before: SubstituteBindings::class, prepend: EnsureHousehold::class);
        $middleware->prependToPriorityList(before: EnsureHousehold::class, prepend: EnsureEmailIsVerified::class);
    })
    ->withExceptions(function (Exceptions $exceptions): void {
        $exceptions->shouldRenderJsonWhen(
            fn (Request $request) => $request->is('api/*') || $request->expectsJson(),
        );
        // Ditolak aturan database: sama seperti tidak berizin.
        $exceptions->map(QueryException::class, fn (QueryException $e) => $e->getCode() === '42501' ? new HttpException(403, 'Anda tidak punya izin untuk ini.', $e) : $e);
        // Isi kueri memuat nominal dan nama, jadi yang masuk log hanya kode kesalahannya.
        $exceptions->report(function (QueryException $e) {
            Log::error('Kesalahan database', ['kode' => $e->getCode(), 'halaman' => request()->route()?->getName()]);

            return false;
        });
        $exceptions->dontFlash(['current_password', 'password', 'password_confirmation', 'code', 'recovery_code', 'token']);
    })->create();
