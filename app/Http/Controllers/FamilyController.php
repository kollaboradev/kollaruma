<?php

namespace App\Http\Controllers;

use App\Models\HouseholdMember;
use App\Models\Invitation;
use App\Models\Role;
use App\Notifications\HouseholdClosing;
use App\Notifications\Invited;
use App\Support\Labels;
use App\Support\Tenant;
use Illuminate\Database\QueryException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Notification;
use Illuminate\Support\Facades\RateLimiter;
use Illuminate\Support\Str;
use Illuminate\Validation\Rule;
use Illuminate\Validation\ValidationException;

/** Anggota keluarga: akun login, undangan, peran, dan data diri. */
class FamilyController extends Controller
{
    /** Hari antara permintaan hapus keluarga dan penghapusannya. */
    private const GRACE = 30;

    public function show()
    {
        $emails = collect(DB::select('SELECT * FROM app.member_emails()'))->keyBy('user_id');

        return view('family', [
            'home' => book(),
            'accounts' => book()->memberships()->with(['role', 'profile'])->where('status', '!=', 'removed')->get(),
            'emails' => $emails,
            'invitations' => Tenant::level('members.invite') === 2 ? book()->invitations()->with('role')->whereNull('accepted_at')->whereNull('revoked_at')->get() : collect(),
            'roles' => $this->grantable(),
            'members' => Tenant::level('accounts.view') === 2 ? book()->members()->with('beneficiary')->orderBy('relation')->orderBy('birth_date')->get() : collect(),
        ]);
    }

    /** Peran yang tidak melebihi izin pengguna ini. Pemilik hanya ditunjuk oleh Pemilik. */
    private function grantable()
    {
        return book()->roles()->whereRaw('app.role_within(id)')->get();
    }

    public function update(Request $request)
    {
        book()->update($request->validate([
            'name' => ['required', 'string', 'max:120'],
            'address' => ['nullable', 'string', 'max:190'],
            'city' => ['nullable', 'string', 'max:80'],
            'phone' => ['nullable', 'string', 'max:30'],
        ], [], ['name' => 'nama keluarga', 'address' => 'alamat', 'city' => 'kota', 'phone' => 'telepon']));

        return back()->with('status', 'Data keluarga disimpan.');
    }

    public function invite(Request $request)
    {
        $roles = $this->grantable()->keyBy('id');
        $data = $request->validateWithBag('invite', [
            'email' => ['required', 'string', 'email', 'max:190'],
            'relationship' => ['required', Rule::in(array_keys(Labels::RELATION))],
            'role_id' => ['required', Rule::in($roles->keys()->all())],
            'consent' => [Rule::requiredIf(fn () => $roles->get($request->input('role_id'))?->key === 'child'), 'boolean'],
        ], ['consent.required' => 'Akun anak memerlukan persetujuan orang tua.', 'role_id.in' => 'Peran ini tidak bisa Anda berikan.'], ['relationship' => 'hubungan', 'role_id' => 'peran']);
        $role = $roles[$data['role_id']];
        if ($role->key === 'child' && ! ($data['consent'] ?? false)) {
            throw ValidationException::withMessages(['consent' => 'Akun anak memerlukan persetujuan orang tua.'])->errorBag('invite');
        }
        $key = 'invite:'.Tenant::householdId();
        if (RateLimiter::tooManyAttempts($key, 20)) {
            throw ValidationException::withMessages(['email' => 'Terlalu banyak undangan hari ini. Coba lagi besok.'])->errorBag('invite');
        }
        RateLimiter::hit($key, 86400);
        $email = mb_strtolower(trim($data['email']));
        $token = Str::random(64);
        Invitation::make($email, $role, $data['relationship'], $token);
        $url = route('invitation', $token);
        $sent = rescue(function () use ($email, $role, $url) {
            Notification::route('mail', $email)->notify(new Invited(book()->name, auth()->user()->profile?->name ?? 'Anggota keluarga', $role->name, $url));

            return true;
        }, false, false);

        return back()->with('status', $sent ? "Undangan dikirim ke $email." : 'Undangan dibuat, tetapi emailnya gagal dikirim. Kirim tautannya sendiri.')->with('invite_url', $url);
    }

    public function revoke(Invitation $invitation)
    {
        abort_unless($invitation->isOpen(), 404);
        $invitation->update(['revoked_at' => now()]);

        return back()->with('status', 'Undangan dibatalkan.');
    }

    /** Ubah peran, hubungan, atau status. Aturan naik peran dan Pemilik terakhir diperiksa lagi oleh database. */
    public function updateMember(Request $request, HouseholdMember $member)
    {
        abort_if($member->status === 'removed', 404);
        $data = $request->validate([
            'role_id' => ['sometimes', 'required', Rule::in([...$this->grantable()->modelKeys(), $member->role_id])],
            'relationship' => ['sometimes', 'required', Rule::in(array_keys(Labels::RELATION))],
            'status' => ['sometimes', 'required', Rule::in(['active', 'suspended', 'removed'])],
        ], ['role_id.in' => 'Peran ini tidak bisa Anda berikan.']);
        // Akun anak yang diberi peran lain dianggap sudah dewasa, jadi data pribadinya tertutup.
        if (isset($data['role_id']) && $member->is_child && Role::find($data['role_id'])->key !== 'child') {
            $data['is_child'] = false;
        }
        try {
            DB::transaction(fn () => $member->forceFill($data)->save());
        } catch (QueryException $e) {
            throw_unless($e->getCode() === 'KN001', $e);
            throw ValidationException::withMessages(['member' => 'Keluarga harus punya minimal satu Pemilik aktif.']);
        }
        Tenant::forget();

        return redirect()->route('family')->with('status', match ($data['status'] ?? null) {
            'removed' => 'Anggota dikeluarkan. Catatan bersama tetap ada.',
            'suspended' => 'Akses anggota dinonaktifkan.',
            default => 'Anggota disimpan.',
        });
    }

    /** Minta penghapusan keluarga. Selama masa tenggang semua orang masih bisa mengekspor data. */
    public function delete(Request $request)
    {
        $request->validate(['confirm' => ['required', Rule::in([book()->name])]], ['confirm.in' => 'Nama keluarga tidak cocok.'], ['confirm' => 'nama keluarga']);
        $at = now()->addDays(self::GRACE);
        book()->forceFill(['delete_at' => $at])->save();
        DB::select("SELECT app.log('household.delete', ?)", [book()->name]);
        foreach (DB::select('SELECT email FROM app.member_emails()') as $m) {
            rescue(fn () => Notification::route('mail', $m->email)->notify(new HouseholdClosing(book()->name, $at)), report: false);
        }

        return redirect()->route('family')->with('status', 'Keluarga akan dihapus pada '.$at->translatedFormat('j F Y').'.');
    }

    public function keep()
    {
        book()->forceFill(['delete_at' => null])->save();
        DB::select("SELECT app.log('household.keep', ?)", [book()->name]);

        return back()->with('status', 'Penghapusan keluarga dibatalkan.');
    }
}
