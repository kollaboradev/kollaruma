<?php

namespace App\Providers;

use App\Actions\CreateUser;
use App\Actions\ResetLinkSent;
use App\Actions\ResetPassword;
use App\Actions\UpdatePassword;
use App\Auth\UserProvider;
use App\Models;
use App\Services\Ledger;
use App\Support\Access;
use App\Support\Tenant;
use Illuminate\Auth\Events\Authenticated;
use Illuminate\Auth\Events\Logout;
use Illuminate\Cache\RateLimiting\Limit;
use Illuminate\Database\Eloquent\Relations\Relation;
use Illuminate\Http\Middleware\TrustProxies;
use Illuminate\Http\Request;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\Blade;
use Illuminate\Support\Facades\Event;
use Illuminate\Support\Facades\RateLimiter;
use Illuminate\Support\Facades\URL;
use Illuminate\Support\Facades\View;
use Illuminate\Support\ServiceProvider;
use Illuminate\Validation\Rules\Password;
use Laravel\Fortify\Contracts\FailedPasswordResetLinkRequestResponse;
use Laravel\Fortify\Contracts\SuccessfulPasswordResetLinkRequestResponse;
use Laravel\Fortify\Fortify;

class AppServiceProvider extends ServiceProvider
{
    public function boot(): void
    {
        if (config('finance.force_https')) {
            URL::forceScheme('https');
        }

        if ($proxies = config('finance.trusted_proxies')) {
            TrustProxies::at($proxies === '*' ? '*' : array_map('trim', explode(',', $proxies)));
        }

        Relation::enforceMorphMap([
            'transaction' => Models\Transaction::class,
            'recurring' => Models\RecurringTransaction::class,
            'asset' => Models\Asset::class,
            'debt' => Models\Debt::class,
            'debt_payment' => Models\DebtPayment::class,
            'investment_trade' => Models\InvestmentTrade::class,
            'ledger_account' => Models\LedgerAccount::class,
            'credit_payment' => Models\CreditPayment::class,
            'user' => Models\User::class,
        ]);

        Password::defaults(fn () => Password::min(8));
        Blade::if('allowed', fn (string $route, mixed $item = null) => ($p = Access::forRoute($route)) && Access::allows($p) && (! $item instanceof Model || Tenant::may($p, $item)));
        $this->authentication();

        // Data untuk formulir catat cepat yang tersedia di semua halaman.
        View::composer('partials.transaction-form', function ($view) {
            $home = book();
            $tx = $view->getData()['tx'] ?? null;
            $keep = fn ($q, $id) => $q->where(fn ($q) => $q->where('is_archived', false)->when($id, fn ($q) => $q->orWhere('id', $id)));
            $view->with([
                'accounts' => app(Ledger::class)->accounts($home, true)
                    ->filter(fn ($a) => ! $a->is_archived || in_array($a->id, [$tx?->account_id, $tx?->to_account_id])),
                'others' => $tx ? collect() : self::otherBooks(),
                'categories' => $keep($home->categories(), $tx?->category_id)->orderBy('code')->get(),
                'beneficiaries' => $keep($home->beneficiaries(), $tx?->beneficiary_id)->orderBy('id')->get(),
            ]);
        });
    }

    /** Rekening di pembukuan lain yang boleh menerima pemindahan dari pembukuan ini. */
    private static function otherBooks()
    {
        $books = array_filter(array_diff_key(Tenant::books(), [Tenant::scope() => true]), fn ($name, $key) => Tenant::in($key, fn () => Tenant::may('transactions.create')), ARRAY_FILTER_USE_BOTH);

        return collect($books)->map(fn ($name, $key) => Tenant::in($key, fn () => book()->accounts()->where('is_archived', false)->orderBy('name')->pluck('name', 'id')))->filter->isNotEmpty();
    }

    private function authentication(): void
    {
        Auth::provider('household', fn ($app, array $config) => new UserProvider($app['hash'], $config['model']));
        Event::listen(Authenticated::class, fn (Authenticated $e) => Tenant::userId() === $e->user->getAuthIdentifier() || Tenant::act($e->user->getAuthIdentifier()));
        Event::listen(Logout::class, fn () => Tenant::act(null));

        $this->app->bind(FailedPasswordResetLinkRequestResponse::class, ResetLinkSent::class);
        $this->app->bind(SuccessfulPasswordResetLinkRequestResponse::class, ResetLinkSent::class);
        Fortify::createUsersUsing(CreateUser::class);
        Fortify::resetUserPasswordsUsing(ResetPassword::class);
        Fortify::updateUserPasswordsUsing(UpdatePassword::class);
        Fortify::loginView('auth.login');
        Fortify::registerView(function () {
            abort_unless(config('finance.allow_registration') || session('invitation'), 404);

            return view('auth.register');
        });
        foreach (['requestPasswordResetLinkView' => 'forgot', 'resetPasswordView' => 'reset', 'verifyEmailView' => 'verify', 'twoFactorChallengeView' => 'code', 'confirmPasswordView' => 'confirm'] as $method => $view) {
            Fortify::$method("auth.$view");
        }

        $email = fn (Request $r) => mb_strtolower((string) $r->input('email'));
        RateLimiter::for('login', fn (Request $r) => [Limit::perMinute(5)->by($email($r).'|'.$r->ip()), Limit::perHour(30)->by('akun|'.$email($r))]);
        RateLimiter::for('two-factor', fn (Request $r) => Limit::perMinute(5)->by('kode|'.$r->session()->get('login.id')));
        // Semua kiriman ke halaman akun: daftar, reset kata sandi, verifikasi, dan konfirmasi kata sandi.
        RateLimiter::for('auth', fn (Request $r) => $r->isMethodSafe() ? Limit::none() : Limit::perMinute(20)->by('akun|'.$r->ip()));
        RateLimiter::for('sensitive', fn (Request $r) => Limit::perMinute(10)->by('penting|'.($r->user()?->id ?? $r->ip())));
    }
}
