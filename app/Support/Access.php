<?php

namespace App\Support;

/** Izin untuk setiap halaman dan aksi. Rute yang tidak terdaftar di sini ditolak. */
class Access
{
    public const RESOURCES = ['transactions', 'accounts', 'budgets', 'debts', 'assets', 'goals'];

    /** Cukup menjadi anggota aktif. */
    public const MEMBER = 'member';

    private const CRUD = [
        'index' => 'view', 'show' => 'view', 'create' => 'create', 'store' => 'create', 'edit' => 'update', 'update' => 'update', 'destroy' => 'delete',
    ];

    /** Awalan rute dengan aksi standar => kelompok izin. */
    private const GROUPS = [
        'transactions' => 'transactions', 'recurring' => 'transactions', 'accounts' => 'accounts', 'categories' => 'accounts', 'beneficiaries' => 'accounts', 'ledger' => 'accounts',
        'assets' => 'assets', 'investments' => 'assets', 'debts' => 'debts', 'goals' => 'goals',
    ];

    private const ROUTES = [
        'dashboard' => self::MEMBER, 'book' => self::MEMBER, 'family' => self::MEMBER, 'leave' => self::MEMBER, 'activity' => self::MEMBER, 'settings' => self::MEMBER,
        'analysis' => 'analysis.view', 'analysis.simulate' => 'analysis.view', 'analysis.explain' => 'analysis.view',
        'analysis.profile' => 'budgets.update', 'analysis.profile.update' => 'budgets.update', 'analysis.check' => 'budgets.update',
        'reports' => 'analysis.view', 'reports.show' => 'analysis.view', 'reports.excel' => 'data.export', 'reports.excel.all' => 'data.export', 'reports.print' => 'data.export', 'reports.pdf' => 'data.export',
        'transactions.export' => 'data.export',
        'budgets.index' => 'budgets.view', 'budgets.update' => 'budgets.update', 'budgets.copy' => 'budgets.update',
        'coa.index' => 'accounts.view', 'coa.edit' => 'accounts.update', 'coa.update' => 'accounts.update', 'coa.destroy' => 'accounts.delete', 'coa.restore' => 'accounts.update',
        'opening' => 'accounts.update', 'opening.update' => 'accounts.update', 'ledger.move' => 'accounts.update', 'ledger.unmove' => 'accounts.update',
        'credit.show' => 'accounts.view', 'credit.pay' => 'transactions.create', 'credit.unpay' => 'transactions.delete',
        'recurring.toggle' => 'transactions.update',
        'assets.sell.list' => 'assets.update', 'assets.value' => 'assets.update', 'assets.sell' => 'assets.update',
        'investments.sell' => 'assets.update', 'investments.refresh' => 'assets.update', 'investments.price' => 'assets.update', 'investments.trade' => 'assets.update', 'investments.income' => 'assets.update', 'investments.untrade' => 'assets.update',
        'debts.pay' => 'debts.update', 'debts.unpay' => 'debts.update',
        'goals.entry' => 'goals.update', 'goals.unentry' => 'goals.update',
        'members.create' => 'members.manage', 'members.store' => 'members.manage', 'members.edit' => 'members.manage', 'members.update' => 'members.manage', 'members.destroy' => 'members.manage', 'members.index' => self::MEMBER,
        'family.update' => 'household.manage', 'family.delete' => 'household.manage', 'family.destroy' => 'household.manage', 'family.keep' => 'household.manage',
        'family.invite' => 'members.invite', 'family.revoke' => 'members.invite', 'family.member.update' => 'members.manage',
        'roles.index' => 'roles.manage', 'roles.store' => 'roles.manage', 'roles.edit' => 'roles.manage', 'roles.update' => 'roles.manage', 'roles.destroy' => 'roles.manage', 'roles.reset' => 'roles.manage',
    ];

    public static function forRoute(?string $name): ?string
    {
        if (isset(self::ROUTES[$name])) {
            return self::ROUTES[$name];
        }
        [$group, $action] = explode('.', (string) $name) + [1 => ''];

        return isset(self::GROUPS[$group], self::CRUD[$action]) ? self::GROUPS[$group].'.'.self::CRUD[$action] : null;
    }

    /** Boleh membuka laporan dan mengekspor: pembukuan pribadi sendiri selalu boleh dibaca dan diekspor pemiliknya. */
    public static function allows(string $permission): bool
    {
        if ($permission === self::MEMBER) {
            return true;
        }
        if (in_array($permission, ['analysis.view', 'data.export']) && Tenant::privateTo() !== null) {
            $own = Tenant::privateTo() === Tenant::userId();

            return Tenant::level('analysis.view') === 2 && ($permission !== 'data.export' || $own || Tenant::level('data.export') === 2);
        }

        return Tenant::may($permission);
    }
}
