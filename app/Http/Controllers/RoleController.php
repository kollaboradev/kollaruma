<?php

namespace App\Http\Controllers;

use App\Models\Permission;
use App\Models\Role;
use App\Support\Labels;
use App\Support\Tenant;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;
use Illuminate\Validation\ValidationException;

/** Daftar peran dan checklist izinnya. Izin yang tidak dicentang berarti ditolak. */
class RoleController extends Controller
{
    public function index()
    {
        return view('roles.index', ['roles' => book()->roles()->with('permissions')->withCount(['members' => fn ($q) => $q->where('status', '!=', 'removed')])->get()]);
    }

    public function store(Request $request)
    {
        $data = $request->validate([
            'name' => ['required', 'string', 'max:60', Rule::unique('roles')->where('household_id', book()->id)],
            'from' => ['nullable', 'uuid', Rule::exists('roles', 'id')->where('household_id', book()->id)->whereNot('key', 'owner')],
        ], [], ['name' => 'nama peran']);
        $role = DB::transaction(function () use ($data) {
            $role = (new Role)->forceFill(['household_id' => book()->id, 'name' => $data['name']]);
            $role->save();
            if ($data['from'] ?? null) {
                DB::insert('INSERT INTO role_permissions (household_id, role_id, permission_id, scope) SELECT household_id, ?, permission_id, scope FROM role_permissions WHERE role_id = ?', [$role->id, $data['from']]);
            }

            return $role;
        });

        return redirect()->route('roles.edit', $role)->with('status', 'Peran dibuat. Atur izinnya di bawah.');
    }

    public function edit(Role $role)
    {
        abort_if($role->isOwner(), 404);

        return view('roles.edit', ['role' => $role, 'granted' => $role->permissions->mapWithKeys(fn ($p) => [$p->key => $p->pivot->scope])]);
    }

    public function update(Request $request, Role $role)
    {
        abort_if($role->isOwner(), 404);
        $keys = Permission::pluck('id', 'key');
        $data = $request->validate([
            'name' => [Rule::requiredIf(! $role->is_system), 'string', 'max:60', Rule::unique('roles')->where('household_id', book()->id)->ignore($role)],
            'permission' => ['array'], 'permission.*' => [Rule::in(['', 'all', 'own'])],
        ], [], ['name' => 'nama peran']);
        $wanted = array_filter(array_intersect_key($data['permission'] ?? [], $keys->all()));
        foreach ($wanted as $key => $scope) {
            // "Buatannya sendiri" hanya berarti untuk data keuangan.
            if ($scope === 'own' && ! isset(Labels::ACTION[explode('.', $key)[1]])) {
                $wanted[$key] = 'all';
            }
        }
        $this->complete($wanted);
        DB::transaction(function () use ($role, $data, $wanted, $keys) {
            if (! $role->is_system) {
                $role->update(['name' => $data['name']]);
            }
            $role->permissions()->detach();
            foreach ($wanted as $key => $scope) {
                DB::table('role_permissions')->insert(['household_id' => book()->id, 'role_id' => $role->id, 'permission_id' => $keys[$key], 'scope' => $scope]);
            }
        });
        Tenant::forget();

        return redirect()->route('roles.index')->with('status', "Izin {$role->name} disimpan dan langsung berlaku.");
    }

    /** Saldo dan analisa dihitung dari transaksi, jadi tidak bisa dibuka tanpa izin melihat transaksi. */
    private function complete(array $wanted): void
    {
        $has = fn (string $key) => ($wanted[$key] ?? null) === 'all';
        foreach (['accounts', 'budgets', 'debts', 'assets', 'goals'] as $r) {
            if ($has("$r.view") && ! $has('transactions.view')) {
                throw ValidationException::withMessages(['permission' => 'Saldo dan ringkasan dihitung dari transaksi. Centang "Lihat semua" pada Transaksi dahulu.']);
            }
        }
        if ($has('analysis.view') && array_filter(['transactions', 'accounts', 'budgets', 'debts', 'assets', 'goals'], fn ($r) => ! $has("$r.view"))) {
            throw ValidationException::withMessages(['permission' => 'Analisa keuangan memakai semua data bersama. Centang "Lihat semua" pada setiap kelompok data dahulu.']);
        }
    }

    public function reset(Role $role)
    {
        abort_if($role->isOwner() || ! $role->is_system, 404);
        DB::select('SELECT app.restore_role(?)', [$role->id]);

        return redirect()->route('roles.index')->with('status', "Izin {$role->name} kembali ke setelan awal.");
    }

    public function destroy(Role $role)
    {
        abort_if($role->is_system, 404);
        if ($role->members()->exists()) {
            return back()->withErrors(['delete' => 'Peran ini masih dipakai atau pernah dipakai anggota. Pindahkan anggotanya ke peran lain dahulu.']);
        }
        $role->delete();

        return redirect()->route('roles.index')->with('status', 'Peran dihapus.');
    }
}
