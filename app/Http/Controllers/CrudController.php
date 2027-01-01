<?php

namespace App\Http\Controllers;

use App\Support\Access;
use App\Support\Tenant;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\Rule;

/** Alur tambah/ubah/hapus yang sama untuk semua data induk. Tiap turunan cukup mendefinisikan isiannya. */
abstract class CrudController extends Controller
{
    /** @var class-string<Model> */
    protected string $model;

    protected string $route;

    protected string $noun;

    /** Isian yang memotong saldo pada data baru, untuk spend_spec(). */
    protected ?array $spend = null;

    /** @return array<string, array{label:string, type?:string, rules:array, options?:array, hint?:string, default?:mixed, show?:string, names?:array}> */
    abstract protected function fields(?Model $item): array;

    public function create()
    {
        return $this->form(null);
    }

    public function edit(string $id)
    {
        return $this->form($this->allow($this->find($id)));
    }

    public function store(Request $request)
    {
        $item = DB::transaction(fn () => $this->persist(new $this->model, $this->validated($request, null)));

        return $this->done($item, 'ditambahkan');
    }

    public function update(Request $request, string $id)
    {
        $item = $this->allow($this->find($id));
        $data = $this->validated($request, $item);
        DB::transaction(fn () => $this->persist($item, $data));

        return $this->done($item, 'disimpan');
    }

    public function destroy(string $id)
    {
        $item = $this->allow($this->find($id));
        if ($reason = $this->blocked($item)) {
            return back()->withErrors(['delete' => $reason]);
        }
        DB::transaction(fn () => $item->delete());

        return redirect($this->home())->with('status', "{$this->noun} dihapus.");
    }

    protected function persist(Model $item, array $data): Model
    {
        $item->fill($data)->save();

        return $item;
    }

    /** Alasan data tidak boleh dihapus, atau null bila boleh. */
    protected function blocked(Model $item): ?string
    {
        return null;
    }

    /** Tujuan pemindahan catatan sebelum data dihapus: id => nama. */
    protected function moveTo(Model $item): array
    {
        return [];
    }

    protected function done(Model $item, string $verb)
    {
        return redirect($this->home())->with('status', "{$this->noun} {$verb}.");
    }

    /** Halaman tujuan setelah menyimpan dan tombol kembali. */
    protected function home(): string
    {
        return route("{$this->route}.index");
    }

    protected function find(string $id): Model
    {
        return $this->model::findOrFail($id);
    }

    /** Izin "buatannya sendiri" diperiksa terhadap datanya, bukan hanya halamannya. */
    private function allow(Model $item): Model
    {
        $permission = Access::forRoute(request()->route()->getName());
        abort_unless(Access::allows($permission) && ($permission === 'members.manage' || Tenant::may($permission, $item)), 403);

        return $item;
    }

    protected function form(?Model $item)
    {
        return view('crud.form', ['item' => $item, 'fields' => $this->fields($item), 'route' => $this->route, 'noun' => $this->noun, 'back' => $this->home(), 'spend' => $item ? null : $this->spend,
            'blocked' => $item ? $this->blocked($item) : null, 'moveTo' => $item ? $this->moveTo($item) : []]);
    }

    protected function validated(Request $request, ?Model $item): array
    {
        $fields = $this->fields($item);
        foreach ($fields as $name => $f) {
            if (($f['type'] ?? '') === 'checkbox') {
                $request->merge([$name => $request->boolean($name)]);
            }
        }

        return $request->validate(array_map(fn ($f) => $f['rules'], $fields), [], array_map(fn ($f) => mb_strtolower($f['label']), $fields));
    }

    protected static function owned(string $table)
    {
        $rule = Rule::exists($table, 'id')->where('household_id', book()->id);

        // Rekening harus dari pembukuan yang terbuka; database memeriksanya sekali lagi.
        return $table === 'accounts' ? $rule->where('private_to', Tenant::privateTo()) : $rule;
    }

    protected static function money(bool $required = true, float $min = 0): array
    {
        return [$required ? 'required' : 'nullable', 'numeric', "min:$min", 'max:999999999999999'];
    }

    protected static function accountOptions(?string $keep = null): array
    {
        return book()->accounts()->where(fn ($q) => $q->where('is_archived', false)->orWhere('id', $keep))
            ->orderBy('name')->pluck('name', 'id')->all();
    }
}
