<?php

namespace App\Http\Controllers;

use App\Actions\CreateUser;
use App\Models\HouseholdMember;
use App\Services\Export;
use App\Support\Tenant;
use Illuminate\Database\QueryException;
use Illuminate\Http\Request;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;

/** Profil Saya: tetap terbuka walaupun pengguna tidak punya keluarga, supaya data pribadinya bisa diekspor dan akunnya dihapus. */
class ProfileController extends Controller
{
    public function show(Request $request)
    {
        return view('profile.show', [
            'user' => $request->user()->load('profile'),
            'sessions' => DB::table('sessions')->where('user_id', auth()->id())->where('last_activity', '>=', now()->subMinutes(config('session.lifetime'))->timestamp)->orderByDesc('last_activity')->get(['id', 'ip_address', 'user_agent', 'last_activity'])
                ->map(fn ($s) => (object) ['key' => hash('sha256', $s->id), 'device' => self::device((string) $s->user_agent), 'ip' => $s->ip_address, 'seen' => Carbon::createFromTimestamp($s->last_activity, config('app.timezone')), 'current' => $s->id === $request->session()->getId()]),
        ]);
    }

    private static function device(string $agent): string
    {
        $os = match (true) {
            str_contains($agent, 'iPhone') => 'iPhone', str_contains($agent, 'iPad') => 'iPad', str_contains($agent, 'Android') => 'Android',
            str_contains($agent, 'Windows') => 'Windows', str_contains($agent, 'Mac OS') => 'Mac', str_contains($agent, 'Linux') => 'Linux', default => 'Perangkat lain',
        };
        $browser = match (true) {
            str_contains($agent, 'Edg/') => 'Edge', str_contains($agent, 'OPR/') => 'Opera', str_contains($agent, 'Firefox') || str_contains($agent, 'FxiOS') => 'Firefox',
            str_contains($agent, 'Chrome') || str_contains($agent, 'CriOS') => 'Chrome', str_contains($agent, 'Safari') => 'Safari', default => null,
        };

        return $browser ? "$browser di $os" : $os;
    }

    public function update(Request $request)
    {
        $data = $request->validate([
            'full_name' => ['nullable', 'string', 'max:120'],
            'nickname' => ['nullable', 'string', 'max:40'],
            'avatar_url' => ['nullable', 'string', 'max:60000', AccountController::image(...)],
        ], [], ['full_name' => 'nama lengkap', 'nickname' => 'nama panggilan', 'avatar_url' => 'foto']);
        $profile = $request->user()->profile()->firstOrNew();
        $profile->forceFill(['id' => auth()->id()] + $data)->save();

        return back()->with('status', 'Profil disimpan.');
    }

    public function email()
    {
        return view('profile.email');
    }

    /** Ganti email: perlu kata sandi lagi, dan alamat barunya harus diverifikasi sebelum aplikasi terbuka. */
    public function updateEmail(Request $request)
    {
        $user = $request->user();
        $data = $request->validate(['email' => ['required', 'string', 'email', 'max:190', CreateUser::freeEmail($user)]]);
        $user->forceFill(['email' => $data['email']]);
        if ($user->isDirty('email')) {
            $user->forceFill(['email_verified_at' => null])->save();
            rescue(fn () => $user->sendEmailVerificationNotification(), report: false);
        }

        return redirect()->route('verification.notice');
    }

    public function endSession(Request $request, string $key)
    {
        $id = DB::table('sessions')->where('user_id', auth()->id())->pluck('id')->first(fn ($id) => hash_equals(hash('sha256', $id), $key));
        abort_unless($id && $id !== $request->session()->getId(), 404);
        $this->forgetDevices();
        DB::table('sessions')->where('id', $id)->delete();

        return back()->with('status', 'Perangkat dikeluarkan.');
    }

    public function endOtherSessions(Request $request)
    {
        $this->forgetDevices();
        DB::table('sessions')->where('user_id', auth()->id())->where('id', '!=', $request->session()->getId())->delete();

        return back()->with('status', 'Semua perangkat lain dikeluarkan.');
    }

    /** Tanpa ini, perangkat yang memilih "tetap masuk" bisa masuk lagi sendiri. */
    private function forgetDevices(): void
    {
        $user = auth()->user();
        $remembered = request()->cookies->has(Auth::guard('web')->getRecallerName());
        $user->forceFill(['remember_token' => \Illuminate\Support\Str::random(60)])->save();
        if ($remembered) {
            Auth::guard('web')->login($user, true);
        }
    }

    public function export(Export $export)
    {
        return view('profile.export', ['shared' => Tenant::level('data.export') === 2]);
    }

    public function download(Request $request, Export $export)
    {
        $shared = $request->boolean('shared');
        abort_if($shared && Tenant::level('data.export') !== 2, 403);
        $file = $export->build($shared);
        DB::select("SELECT app.log('data.export', ?)", [$shared ? 'Data bersama' : 'Data pribadi']);

        return response()->download($file, ($shared ? 'data-keluarga-' : 'data-pribadi-').today()->toDateString().'.zip', ['Cache-Control' => 'private, no-store'])->deleteFileAfterSend();
    }

    public function confirmDelete()
    {
        $member = HouseholdMember::with('household')->where('user_id', auth()->id())->where('status', '!=', 'removed')->first();
        $others = $member && Tenant::member() ? HouseholdMember::where('household_id', $member->household_id)->where('user_id', '!=', auth()->id())->where('status', '!=', 'removed')->count() : 0;

        return view('profile.delete', ['alone' => Tenant::member() && $others === 0]);
    }

    public function destroy(Request $request)
    {
        $request->validate(['confirm' => ['required', 'in:HAPUS']], ['confirm.in' => 'Tulis HAPUS dengan huruf besar.'], ['confirm' => 'konfirmasi']);
        $user = $request->user();
        try {
            DB::transaction(function () use ($user) {
                DB::select('SELECT app.delete_me()');
                DB::table('sessions')->where('user_id', $user->id)->delete();
            });
        } catch (QueryException $e) {
            throw_unless($e->getCode() === 'KN001', $e);
            throw ValidationException::withMessages(['confirm' => 'Anda satu-satunya Pemilik. Tunjuk Pemilik lain dahulu, atau hapus keluarganya.']);
        }
        // Barisnya sudah tidak ada, jadi sesi cukup dibuang tanpa menyimpan ulang akunnya.
        Auth::guard('web')->logoutCurrentDevice();
        $request->session()->invalidate();
        $request->session()->regenerateToken();

        return redirect()->route('login')->with('status', 'Akun dan data pribadi Anda sudah dihapus.');
    }
}
