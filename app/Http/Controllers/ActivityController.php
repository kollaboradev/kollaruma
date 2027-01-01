<?php

namespace App\Http\Controllers;

use App\Models\AuditLog;
use App\Support\Tenant;
use Illuminate\Http\Request;

/** Siapa melakukan apa dan kapan. Database hanya mengirim baris yang boleh dilihat pengguna ini. */
class ActivityController extends Controller
{
    public function __invoke(Request $request)
    {
        $by = $request->validate(['by' => ['nullable', 'uuid']])['by'] ?? null;

        return view('activity', [
            'logs' => AuditLog::with('actor')->when($by, fn ($q) => $q->where('actor_id', $by))->orderByDesc('created_at')->orderByDesc('id')->paginate(50)->withQueryString(),
            'people' => Tenant::level('audit.view') === 2 ? book()->memberships()->with('profile')->get()->pluck('profile.name', 'user_id') : collect(),
            'by' => $by,
        ]);
    }
}
