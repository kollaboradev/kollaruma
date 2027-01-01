<?php

namespace Tests;

use App\Auth\UserProvider;
use App\Models\User;
use App\Support\Tenant;
use Closure;
use Database\Factories\UserFactory;
use Illuminate\Database\QueryException;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Str;

/** Keluarga A dan B, masing-masing dengan kelima peran, data bersama, rekening pribadi, dan catatan anak. */
trait TwoFamilies
{
    public const ROLES = ['owner', 'manager', 'member', 'child', 'viewer'];

    /** @var array<string, array<string, User>> */
    protected array $people = [];

    /** @var array<string, array<string, string>> nama data => ID */
    protected array $ids = [];

    protected function families(string ...$names): void
    {
        foreach ($names ?: ['A', 'B'] as $f) {
            $owner = UserFactory::owner("Keluarga $f", 'husband', strtolower("owner.$f@example.com"), "Owner $f");
            $this->people[$f] = ['owner' => $owner];
            foreach (array_slice(self::ROLES, 1) as $role) {
                $this->people[$f][$role] = UserFactory::join($owner, $role, $role === 'child' ? 'child' : 'other', strtolower("$role.$f@example.com"), ucfirst($role)." $f");
            }
            Tenant::as($owner->id, fn () => $this->fill($f));
        }
    }

    private function fill(string $f): void
    {
        $home = book();
        $cat = $home->categories()->where('code', '5-1000')->value('id');
        $acc = $home->accounts()->create(['name' => "Bank $f", 'type' => 'bank', 'opening_balance' => 1000000]);
        $card = $home->accounts()->create(['name' => "Kartu $f", 'type' => 'credit', 'opening_balance' => 0]);
        $tx = $home->transactions()->create(['date' => today(), 'type' => 'expense', 'account_id' => $acc->id, 'category_id' => $cat, 'amount' => 1000, 'description' => "Rahasia $f"]);
        $debt = $home->debts()->create(['direction' => 'payable', 'name' => "Utang $f", 'type' => 'other', 'start_date' => today(), 'initial_balance' => 100000, 'balance' => 100000]);
        $asset = $home->assets()->create(['name' => "Aset $f", 'type' => 'other', 'acquired_at' => today(), 'cost' => 5000, 'current_value' => 5000, 'method' => 'none']);
        $inv = $home->investments()->create(['type' => 'mutual_fund', 'name' => "Dana $f"]);
        $trade = $inv->trades()->create(['side' => 'buy', 'date' => today(), 'quantity' => 1, 'price' => 100]);
        $goal = $home->goals()->create(['type' => 'saving', 'name' => "Target $f", 'target_amount' => 1000]);
        $pay = $debt->payments()->create(['date' => today(), 'account_id' => $acc->id, 'principal' => 10, 'interest' => 0]);
        $ledger = $home->ledgerAccounts()->create(['code' => '1-1600', 'name' => "Jaminan $f", 'type' => 'asset', 'section' => 'Aset lancar']);
        $rec = $home->recurring()->create(['type' => 'expense', 'description' => "Rutin $f", 'amount' => 10, 'account_id' => $acc->id, 'category_id' => $cat, 'frequency' => 'monthly', 'start_date' => today()->addMonth(), 'next_date' => today()->addMonth()]);
        $home->budgets()->create(['category_id' => $cat, 'period' => today()->startOfMonth(), 'amount' => 5000]);
        $credit = DB::table('credit_payments')->insertGetId(['household_id' => $home->id, 'created_by' => Tenant::userId(), 'account_id' => $card->id, 'from_account_id' => $acc->id, 'date' => today()->toDateString(), 'principal' => 1, 'interest' => 0], 'id');
        $person = $home->members()->create(['name' => "Orang $f", 'relation' => 'child']);
        $asset->valuations()->create(['date' => today(), 'value' => 5000]);
        $this->ids[$f] = [
            'household' => $home->id, 'account' => $acc->id, 'card' => $card->id, 'transaction' => $tx->id, 'debt' => $debt->id, 'asset' => $asset->id, 'investment' => $inv->id, 'trade' => $trade->id,
            'goal' => $goal->id, 'entry' => $goal->entries()->create(['date' => today(), 'amount' => 5])->id, 'payment' => $pay->id, 'credit' => $credit, 'ledger' => $ledger->id, 'recurring' => $rec->id,
            'category' => $cat, 'beneficiary' => $home->beneficiaries()->value('id'), 'person' => $person->id,
            'member' => $home->memberships()->where('user_id', $this->people[$f]['member']->id)->value('id'), 'role' => $home->roles()->where('key', 'member')->value('id'),
        ];
        foreach (['owner', 'manager', 'member'] as $role) {
            $this->ids[$f]["private_$role"] = $this->privateAccount($this->people[$f][$role], "Pribadi $role $f");
        }
        // Rekening anak dibuat orang tua, transaksinya dicatat anak.
        $kid = $this->people[$f]['child'];
        $this->ids[$f]['child_account'] = Tenant::in($kid->id, fn () => $home->accounts()->create(['name' => "Uang saku $f", 'type' => 'cash', 'opening_balance' => 50000])->id);
        $this->ids[$f]['child_goal'] = Tenant::as($kid->id, fn () => Tenant::in($kid->id, function () use ($home, $f, $kid, $cat) {
            $home->transactions()->create(['date' => today(), 'type' => 'expense', 'account_id' => $this->ids[$f]['child_account'], 'category_id' => $cat, 'amount' => 500, 'description' => "Jajan $f"]);

            return $home->goals()->create(['type' => 'saving', 'name' => "Sepeda $f", 'target_amount' => 9000])->id;
        }));
    }

    protected function privateAccount(User $user, string $name, float $opening = 7777000, bool $share = false): string
    {
        return Tenant::as($user->id, fn () => Tenant::in($user->id, function () use ($name, $opening, $share) {
            $a = book()->accounts()->create(['name' => $name, 'type' => 'bank', 'opening_balance' => $opening, 'share_total' => $share]);
            book()->transactions()->create(['date' => today(), 'type' => 'expense', 'account_id' => $a->id, 'category_id' => book()->categories()->where('code', '5-1000')->value('id'), 'amount' => 3000, 'description' => "Belanja $name"]);

            return $a->id;
        }));
    }

    /** Masuk lewat sesi biasa, bukan kunci admin. */
    protected function login(string $family, string $role): User
    {
        $user = $this->people[$family][$role];
        $this->flushSession();
        $this->actingAs(UserProvider::findByEmail($user->email));
        Tenant::act($user->id);

        return $user;
    }

    /** Jalankan pernyataan SQL dan pastikan database menolaknya atau tidak mengubah apa pun. */
    protected function assertDenied(Closure $run, string $what): void
    {
        try {
            $changed = DB::transaction(function () use ($run) {
                $n = $run();
                throw_if($n, new \DomainException((string) $n));

                return $n;
            });
            $this->assertSame(0, (int) $changed, $what);
        } catch (QueryException $e) {
            // 42501 izin, 23503 relasi antar keluarga, 23514 dan P0001 aturan data.
            $this->assertContains($e->getCode(), ['42501', '23503'], "$what: ".$e->getMessage());
        } catch (\DomainException $e) {
            $this->fail("$what: database mengubah {$e->getMessage()} baris");
        }
    }

    protected static function anyId(): string
    {
        return (string) Str::uuid7();
    }
}
