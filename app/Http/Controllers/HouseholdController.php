<?php

namespace App\Http\Controllers;

use App\Models\HouseholdMember;
use App\Models\Invitation;
use App\Services\Defaults;
use App\Support\Access;
use App\Support\Labels;
use App\Support\Tenant;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;

/** Membuat keluarga baru, menerima undangan, dan memilih pembukuan. */
class HouseholdController extends Controller
{
    /** Halaman yang tetap terbuka setelah pembukuan diganti. */
    public const PAGES = ['dashboard', 'transactions.index', 'accounts.index', 'budgets.index', 'assets.index', 'investments.index', 'debts.index', 'goals.index', 'recurring.index', 'analysis', 'reports', 'coa.index'];

    /** Halaman untuk akun yang belum punya keluarga, dinonaktifkan, atau sudah dikeluarkan. */
    public function start()
    {
        if (Tenant::member()) {
            return redirect()->route('dashboard');
        }
        if ($token = session('invitation')) {
            return redirect()->route('invitation', $token);
        }

        return view('household.start', ['membership' => HouseholdMember::where('user_id', auth()->id())->orderByDesc('updated_at')->first()]);
    }

    public function store(Request $request, Defaults $defaults)
    {
        $data = $request->validate([
            'name' => ['required', 'string', 'max:120'],
            'relationship' => ['required', Rule::in(array_keys(Labels::RELATION))],
        ], [], ['name' => 'nama keluarga', 'relationship' => 'hubungan']);
        // Akun yang masih terdaftar di keluarga lain tidak bisa membuat keluarga kedua.
        abort_if(HouseholdMember::where('user_id', auth()->id())->where('status', '!=', 'removed')->exists(), 403);
        DB::transaction(function () use ($data, $defaults) {
            DB::select('SELECT app.create_household(?, ?)', [$data['name'], $data['relationship']]);
            Tenant::forget();
            $defaults->create(book());
        });

        return redirect()->route('dashboard')->with('status', 'Keluarga dibuat. Anda menjadi Pemilik.');
    }

    /** Pindah pembukuan: Keluarga, Pribadi, atau catatan anak. */
    public function book(Request $request)
    {
        $books = Tenant::books();
        $data = $request->validate(['book' => ['required', Rule::in(array_keys($books))], 'to' => ['nullable', Rule::in(self::PAGES)]]);
        $key = $data['book'];
        $request->session()->put('book', $key);
        $request->session()->forget('from_coa');

        Tenant::open($key);
        $to = $data['to'] ?? 'dashboard';

        return redirect()->route(Access::allows(Access::forRoute($to)) ? $to : 'dashboard');
    }

    public function invitation(string $token)
    {
        $invitation = $this->find($token);
        if ($invitation->state === 'open') {
            session(['invitation' => $token, 'invitation_child' => $invitation->role_key === 'child']);
        }
        $user = auth()->user();

        return view('household.invitation', [
            'token' => $token, 'invitation' => $invitation,
            'match' => $user && mb_strtolower($user->email) === mb_strtolower($invitation->email),
            'busy' => $user && HouseholdMember::where('user_id', $user->id)->where('status', '!=', 'removed')->exists(),
        ]);
    }

    public function accept(Request $request, string $token)
    {
        $invitation = $this->find($token);
        if ($invitation->role_key === 'child') {
            $request->validate(['aware' => ['accepted']], ['aware.accepted' => 'Centang pemberitahuan ini dahulu.']);
        }
        $result = DB::selectOne('SELECT app.accept_invitation(?) AS state', [Invitation::hash($token)])->state;
        if ($result !== 'ok') {
            return back()->withErrors(['invitation' => match ($result) {
                'used' => 'Undangan ini sudah dipakai.',
                'expired' => 'Undangan ini sudah kedaluwarsa. Minta undangan baru.',
                'revoked' => 'Undangan ini sudah dibatalkan.',
                'email' => 'Undangan ini untuk alamat email lain. Masuk dengan email yang diundang.',
                'unverified' => 'Verifikasi email Anda dahulu.',
                'active' => 'Akun Anda masih terdaftar di keluarga lain. Keluar dari keluarga itu dahulu. Datanya tidak digabung otomatis.',
                'consent' => 'Undangan anak ini belum disetujui orang tua.',
                default => 'Undangan tidak ditemukan.',
            }]);
        }
        Tenant::forget();
        $request->session()->forget(['invitation', 'invitation_child', 'book']);

        return redirect()->route('dashboard')->with('status', "Anda bergabung ke {$invitation->household}.");
    }

    public function leave(Request $request)
    {
        try {
            DB::transaction(fn () => DB::select('SELECT app.leave_household()'));
        } catch (\Illuminate\Database\QueryException $e) {
            throw_unless($e->getCode() === 'KN001', $e);

            return back()->withErrors(['leave' => 'Anda satu-satunya Pemilik. Tunjuk Pemilik lain dahulu, atau hapus keluarganya.']);
        }
        Tenant::forget();
        $request->session()->forget('book');

        return redirect()->route('start');
    }

    private function find(string $token): object
    {
        return DB::selectOne('SELECT * FROM app.find_invitation(?)', [Invitation::hash($token)]) ?? abort(404);
    }
}
