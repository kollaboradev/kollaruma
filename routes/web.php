<?php

use App\Http\Controllers\AccountController;
use App\Http\Controllers\ActivityController;
use App\Http\Controllers\AnalysisController;
use App\Http\Controllers\AssetController;
use App\Http\Controllers\BeneficiaryController;
use App\Http\Controllers\BudgetController;
use App\Http\Controllers\CategoryController;
use App\Http\Controllers\ChartController;
use App\Http\Controllers\CreditController;
use App\Http\Controllers\DashboardController;
use App\Http\Controllers\DebtController;
use App\Http\Controllers\FamilyController;
use App\Http\Controllers\GoalController;
use App\Http\Controllers\HouseholdController;
use App\Http\Controllers\InvestmentController;
use App\Http\Controllers\LedgerAccountController;
use App\Http\Controllers\MemberController;
use App\Http\Controllers\RecurringController;
use App\Http\Controllers\ProfileController;
use App\Http\Controllers\ReportController;
use App\Http\Controllers\RoleController;
use App\Http\Controllers\TransactionController;
use App\Http\Middleware\GuardBalance;
use App\Services\Accounting\Reports;
use Illuminate\Support\Facades\Route;

Route::get('/manifest.webmanifest', fn () => response()->json([
    'name' => config('app.name'), 'short_name' => config('app.name'), 'lang' => 'id', 'start_url' => '/', 'scope' => '/',
    'display' => 'standalone', 'background_color' => '#f7faff', 'theme_color' => '#f7faff',
    'icons' => [
        ['src' => '/icons/icon-192.png', 'sizes' => '192x192', 'type' => 'image/png'],
        ['src' => '/icons/icon-512.png', 'sizes' => '512x512', 'type' => 'image/png'],
        ['src' => '/icons/icon-512.png', 'sizes' => '512x512', 'type' => 'image/png', 'purpose' => 'maskable'],
    ],
], 200, ['Content-Type' => 'application/manifest+json']))->name('manifest');

// Masuk, daftar, lupa kata sandi, verifikasi email, dan verifikasi dua langkah: rute Fortify, lihat config/fortify.php.

Route::get('/undangan/{token}', [HouseholdController::class, 'invitation'])->middleware('throttle:sensitive')->name('invitation');

// Terbuka untuk setiap akun, termasuk yang belum punya keluarga atau sudah dikeluarkan.
Route::middleware(['auth', 'household:optional'])->group(function () {
    Route::get('/profil', [ProfileController::class, 'show'])->name('profile');
    Route::put('/profil', [ProfileController::class, 'update'])->name('profile.update');
    Route::delete('/profil/perangkat', [ProfileController::class, 'endOtherSessions'])->name('profile.sessions.others');
    Route::delete('/profil/perangkat/{key}', [ProfileController::class, 'endSession'])->name('profile.sessions.end');
    // Tindakan penting meminta kata sandi lagi.
    Route::middleware(['password.confirm', 'throttle:sensitive'])->group(function () {
        Route::get('/profil/email', [ProfileController::class, 'email'])->name('profile.email');
        Route::put('/profil/email', [ProfileController::class, 'updateEmail'])->name('profile.email.update');
        Route::get('/profil/ekspor', [ProfileController::class, 'export'])->name('profile.export');
        Route::post('/profil/ekspor', [ProfileController::class, 'download'])->name('profile.export.download');
        Route::get('/profil/hapus', [ProfileController::class, 'confirmDelete'])->name('profile.delete');
        Route::delete('/profil/hapus', [ProfileController::class, 'destroy'])->name('profile.destroy');
    });
    Route::middleware('verified')->group(function () {
        Route::get('/mulai', [HouseholdController::class, 'start'])->name('start');
        Route::post('/mulai', [HouseholdController::class, 'store'])->name('start.store');
        Route::post('/undangan/{token}', [HouseholdController::class, 'accept'])->middleware('throttle:sensitive')->name('invitation.accept');
    });
});

// Data keluarga. Izin tiap rute ada di App\Support\Access; rute yang tidak terdaftar di sana ditolak.
Route::middleware(['auth', 'verified', 'household', 'item', GuardBalance::class])->scopeBindings()->group(function () {
    Route::withoutMiddleware(GuardBalance::class)->group(function () {
        Route::post('/pembukuan', [HouseholdController::class, 'book'])->name('book');
        Route::get('/aktivitas', ActivityController::class)->name('activity');
        Route::post('/keluarga/undang', [FamilyController::class, 'invite'])->name('family.invite');
        Route::delete('/keluarga/undangan/{invitation}', [FamilyController::class, 'revoke'])->name('family.revoke');
        Route::put('/keluarga/akun/{member}', [FamilyController::class, 'updateMember'])->name('family.member.update');
        Route::post('/keluarga/keluar', [HouseholdController::class, 'leave'])->middleware('password.confirm')->name('leave');
        Route::get('/keluarga/hapus', fn () => view('household.delete'))->middleware('password.confirm')->name('family.delete');
        Route::delete('/keluarga', [FamilyController::class, 'delete'])->middleware('password.confirm')->name('family.destroy');
        Route::post('/keluarga/batal-hapus', [FamilyController::class, 'keep'])->name('family.keep');
        Route::get('/peran', [RoleController::class, 'index'])->name('roles.index');
        Route::post('/peran', [RoleController::class, 'store'])->name('roles.store');
        Route::get('/peran/{role}', [RoleController::class, 'edit'])->name('roles.edit');
        Route::put('/peran/{role}', [RoleController::class, 'update'])->name('roles.update');
        Route::post('/peran/{role}/awal', [RoleController::class, 'reset'])->name('roles.reset');
        Route::delete('/peran/{role}', [RoleController::class, 'destroy'])->name('roles.destroy');
    });

    Route::get('/', [DashboardController::class, 'index'])->name('dashboard');
    Route::get('/analisa', [AnalysisController::class, 'show'])->name('analysis');
    Route::get('/analisa/data', [AnalysisController::class, 'profile'])->name('analysis.profile');
    Route::put('/analisa/data', [AnalysisController::class, 'saveProfile'])->name('analysis.profile.update');
    Route::post('/analisa/rencana', [AnalysisController::class, 'check'])->withoutMiddleware(GuardBalance::class)->name('analysis.check');
    Route::post('/analisa/simulasi', [AnalysisController::class, 'simulate'])->withoutMiddleware(GuardBalance::class)->name('analysis.simulate');
    // Menunggu AI tidak boleh menahan pencatatan lain, dan jumlahnya dibatasi karena berbayar.
    Route::post('/analisa/penjelasan', [AnalysisController::class, 'explain'])->withoutMiddleware(GuardBalance::class)->middleware('throttle:6,60')->name('analysis.explain');
    Route::get('/laporan', [DashboardController::class, 'report'])->name('reports');
    Route::get('/laporan/excel', [ReportController::class, 'excel'])->name('reports.excel.all');
    Route::get('/laporan/{slug}', [ReportController::class, 'show'])->whereIn('slug', array_keys(Reports::LIST))->name('reports.show');
    Route::get('/laporan/{slug}/excel', [ReportController::class, 'excel'])->whereIn('slug', array_keys(Reports::LIST))->name('reports.excel');
    Route::get('/laporan/{slug}/cetak', [ReportController::class, 'print'])->whereIn('slug', array_keys(Reports::LIST))->name('reports.print');
    Route::get('/laporan/{slug}/pdf', [ReportController::class, 'pdf'])->whereIn('slug', array_keys(Reports::LIST))->name('reports.pdf');

    Route::get('/transaksi/ekspor', [TransactionController::class, 'export'])->name('transactions.export');
    Route::resource('transaksi', TransactionController::class)->except(['show', 'create'])->names('transactions')->parameters(['transaksi' => 'transaction']);

    Route::get('/anggaran', [BudgetController::class, 'index'])->name('budgets.index');
    Route::put('/anggaran', [BudgetController::class, 'update'])->name('budgets.update');
    Route::post('/anggaran/salin', [BudgetController::class, 'copy'])->name('budgets.copy');

    Route::get('/akun', [ChartController::class, 'index'])->name('coa.index');
    Route::get('/akun/{code}/nama', [ChartController::class, 'edit'])->name('coa.edit');
    Route::put('/akun/{code}/nama', [ChartController::class, 'update'])->name('coa.update');
    Route::delete('/akun/{code}/nama', [ChartController::class, 'destroy'])->name('coa.destroy');
    Route::post('/akun/{code}/pulihkan', [ChartController::class, 'restore'])->name('coa.restore');
    Route::resource('akun/neraca', LedgerAccountController::class)->names('ledger')->parameters(['neraca' => 'id'])->whereUuid('id');
    Route::post('/akun/neraca/{ledger}/mutasi', [LedgerAccountController::class, 'move'])->name('ledger.move');
    Route::delete('/akun/neraca/{ledger}/mutasi/{transaction}', [LedgerAccountController::class, 'unmove'])->withoutScopedBindings()->name('ledger.unmove');
    Route::get('/saldo-awal', [ChartController::class, 'opening'])->name('opening');
    Route::put('/saldo-awal', [ChartController::class, 'saveOpening'])->name('opening.update');
    Route::get('/rekening/{account}/tagihan', [CreditController::class, 'show'])->whereUuid('account')->name('credit.show');
    Route::post('/rekening/{account}/tagihan', [CreditController::class, 'pay'])->name('credit.pay');
    Route::delete('/rekening/{account}/tagihan/{payment}', [CreditController::class, 'unpay'])->withoutScopedBindings()->name('credit.unpay');

    foreach (['rekening' => ['accounts', AccountController::class], 'kategori' => ['categories', CategoryController::class], 'peruntukan' => ['beneficiaries', BeneficiaryController::class], 'rutin' => ['recurring', RecurringController::class], 'anggota' => ['members', MemberController::class]] as $path => [$name, $controller]) {
        Route::resource($path, $controller)->except('show')->names($name)->parameters([$path => 'id'])->whereUuid('id');
    }
    Route::get('/aset/jual', [AssetController::class, 'sellList'])->name('assets.sell.list');
    Route::get('/investasi/jual', [InvestmentController::class, 'sell'])->name('investments.sell');
    // Di luar GuardBalance: menunggu jawaban sumber harga tidak boleh menahan pencatatan lain.
    Route::post('/investasi/perbarui-harga', [InvestmentController::class, 'refresh'])->withoutMiddleware(GuardBalance::class)->middleware('throttle:6,1')->name('investments.refresh');
    foreach (['aset' => ['assets', AssetController::class], 'utang' => ['debts', DebtController::class], 'investasi' => ['investments', InvestmentController::class], 'target' => ['goals', GoalController::class]] as $path => [$name, $controller]) {
        Route::resource($path, $controller)->names($name)->parameters([$path => 'id'])->whereUuid('id');
    }

    Route::post('/rutin/{recurring}/status', [RecurringController::class, 'toggle'])->name('recurring.toggle');
    Route::post('/aset/{asset}/nilai', [AssetController::class, 'value'])->name('assets.value');
    Route::post('/aset/{asset}/jual', [AssetController::class, 'sell'])->name('assets.sell');
    Route::post('/utang/{debt}/bayar', [DebtController::class, 'pay'])->name('debts.pay');
    Route::delete('/utang/{debt}/bayar/{payment}', [DebtController::class, 'unpay'])->name('debts.unpay');
    Route::post('/investasi/{investment}/harga', [InvestmentController::class, 'price'])->name('investments.price');
    Route::post('/investasi/{investment}/transaksi', [InvestmentController::class, 'trade'])->name('investments.trade');
    Route::post('/investasi/{investment}/hasil', [InvestmentController::class, 'income'])->name('investments.income');
    Route::delete('/investasi/{investment}/transaksi/{trade}', [InvestmentController::class, 'untrade'])->name('investments.untrade');
    Route::post('/target/{goal}/alokasi', [GoalController::class, 'entry'])->name('goals.entry');
    Route::delete('/target/{goal}/alokasi/{entry}', [GoalController::class, 'unentry'])->name('goals.unentry');

    Route::get('/keluarga', [FamilyController::class, 'show'])->name('family');
    Route::put('/keluarga', [FamilyController::class, 'update'])->name('family.update');

    Route::redirect('/pengaturan', '/profil')->name('settings');
});
