<?php

namespace App\Http\Controllers;

use App\Services\Accounting\Reports;
use App\Services\Depreciation;
use App\Services\Recurring;
use App\Support\Pdf;
use App\Support\Xlsx;
use Illuminate\Http\Request;
use Illuminate\Validation\Rule;

class ReportController extends Controller
{
    public function __construct(private Depreciation $depreciation, private Recurring $recurring) {}

    public function show(Request $request, string $slug)
    {
        [$from, $to, $reports] = $this->prepare($request);
        $account = $request->input('akun');
        $accounts = $slug === 'buku-besar' ? $reports->usedAccounts() : [];
        if ($accounts && $account !== 'semua' && ! isset($accounts[$account])) {
            $account = (string) array_key_first($accounts);
        }

        return view('report', ['report' => $reports->make($slug, $account), 'from' => $from, 'to' => $to, 'accounts' => $accounts, 'account' => $account]);
    }

    /** Satu laporan, atau semuanya dalam satu berkas bila $slug kosong. */
    public function excel(Request $request, ?string $slug = null)
    {
        [$from, $to, $reports] = $this->prepare($request);
        $account = $request->input('akun');
        $data = array_map(fn ($s) => $reports->make($s, $s === $slug && $account !== 'semua' ? $account : null), $slug ? [$slug] : array_keys(Reports::LIST));

        return response(Xlsx::build($data), 200, [
            'Content-Type' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            'Content-Disposition' => 'attachment; filename="'.($slug ?? 'laporan-keuangan')."-$from-$to.xlsx\"",
        ]);
    }

    /** Pratinjau cetak. Pilihan kertas diatur di halaman, PDF-nya dibuat ulang setiap kali berubah. */
    public function print(Request $request, string $slug)
    {
        [$from, $to, $reports] = $this->prepare($request);
        $report = $reports->make($slug, $request->input('akun') === 'semua' ? null : $request->input('akun'));

        return view('print', ['report' => $report, 'query' => array_filter(['from' => $from, 'to' => $to, 'akun' => $request->input('akun')]), 'wide' => count($report['columns']) > 6]);
    }

    public function pdf(Request $request, string $slug)
    {
        $margin = ['nullable', 'numeric', 'between:0,60'];
        $o = $request->validate([
            'paper' => ['nullable', Rule::in(array_keys(Pdf::PAPER))], 'orientation' => ['nullable', 'in:portrait,landscape'],
            'font' => ['nullable', Rule::in(array_keys(Pdf::FONT))], 'size' => ['nullable', 'numeric', 'between:6,14'],
            'top' => $margin, 'right' => $margin, 'bottom' => $margin, 'left' => $margin, 'sign' => ['nullable', 'boolean'],
        ]);
        $o = array_filter($o, fn ($v) => $v !== null) + ['paper' => 'a4', 'orientation' => 'portrait', 'font' => 'OpenSans', 'size' => 9, 'top' => 15, 'right' => 15, 'bottom' => 15, 'left' => 15, 'sign' => false];
        [$from, $to, $reports] = $this->prepare($request);
        $account = $request->input('akun');
        $people = book()->members()->whereIn('relation', ['husband', 'wife'])->orderBy('relation')->pluck('name', 'relation');
        $signers = [['Suami', $people['husband'] ?? ''], ['Istri', $people['wife'] ?? '']];
        $pdf = Pdf::build($reports->make($slug, $account === 'semua' ? null : $account), $o, book(), $signers);

        return response($pdf, 200, [
            'Content-Type' => 'application/pdf', 'Cache-Control' => 'private, no-store',
            'Content-Disposition' => ($request->boolean('unduh') ? 'attachment' : 'inline')."; filename=\"$slug-$from-$to.pdf\"",
        ]);
    }

    private function prepare(Request $request): array
    {
        $data = $request->validate([
            'from' => ['nullable', 'date_format:Y-m', 'after_or_equal:1990-01'], 'to' => ['nullable', 'date_format:Y-m', 'after_or_equal:from', 'before_or_equal:2100-12'], 'akun' => ['nullable', 'string', 'max:10'],
        ], ['to.after_or_equal' => 'Bulan akhir harus sama dengan atau setelah bulan awal.'], ['from' => 'bulan awal', 'to' => 'bulan akhir']);
        $to = $data['to'] ?? today()->format('Y-m');
        $from = $data['from'] ?? substr($to, 0, 4).'-01';
        $this->recurring->run(book());
        $this->depreciation->syncAll(book());

        return [$from, $to, new Reports(book(), month_range($from)[0], month_range($to)[1])];
    }
}
