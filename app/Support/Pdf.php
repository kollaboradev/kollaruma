<?php

namespace App\Support;

use App\Models\Household;
use Illuminate\Support\Carbon;
use tFPDF;

/**
 * Laporan menjadi PDF. Lebar kolom mengikuti isinya, dan huruf mengecil sendiri
 * bila tabel tidak muat, sehingga tidak ada angka yang terpotong di kertas mana pun.
 */
class Pdf extends tFPDF
{
    /** Lebar dan tinggi dalam milimeter. */
    public const PAPER = ['a4' => ['A4 (21 x 29,7 cm)', 210, 297], 'f4' => ['F4 / Folio (21,5 x 33 cm)', 215, 330]];

    public const FONT = ['OpenSans' => 'Open Sans', 'Montserrat' => 'Montserrat', 'Roboto' => 'Roboto', 'Helvetica' => 'Arial / Helvetica', 'Times' => 'Times'];

    private const MIN_SIZE = 4.5;

    private const INK = [10, 20, 40];

    private const SOFT = [76, 91, 117];

    private float $size;

    private string $family;

    private bool $unicode;

    /** @var float[] */
    private array $widths = [];

    private array $columns = [];

    /** @var array<string, float> */
    private array $measured = [];

    private string $footerText = '';

    /**
     * @param  array  $report  hasil Reports::make
     * @param  array{paper:string, orientation:string, font:string, size:float, top:float, right:float, bottom:float, left:float, sign:bool}  $o
     * @param  array<int, array{0:string, 1:string}>  $signers  [jabatan, nama]
     */
    public static function build(array $report, array $o, Household $family, array $signers = []): string
    {
        [, $w, $h] = self::PAPER[$o['paper']];
        $pdf = new self($o['orientation'] === 'landscape' ? 'L' : 'P', 'mm', [$w, $h]);
        $pdf->family = $o['font'];
        $pdf->unicode = ! in_array($o['font'], ['Helvetica', 'Times']);
        $pdf->size = (float) $o['size'];
        if ($pdf->unicode) {
            defined('_SYSTEM_TTFONTS') || define('_SYSTEM_TTFONTS', resource_path('fonts').'/');
            $pdf->AddFont($o['font'], '', $o['font'].'-Regular.ttf', true);
            $pdf->AddFont($o['font'], 'B', $o['font'].'-Bold.ttf', true);
        }
        $pdf->SetTitle($report['title'], true);
        $pdf->SetCreator(config('app.name'), true);
        $pdf->SetMargins($o['left'], $o['top'], $o['right']);
        $pdf->cMargin = 0;
        $pdf->SetAutoPageBreak(false, $o['bottom']);
        $pdf->AliasNbPages('{nb}');
        $pdf->footerText = $family->name.', dicetak '.Carbon::now()->translatedFormat('j F Y H.i');
        $pdf->heading($report, $family);
        $report['slug'] === 'catatan' ? $pdf->notes($report['rows']) : $pdf->table($report);
        foreach ($report['notes'] as $note) {
            $pdf->paragraph($note, $pdf->size * 0.9, self::SOFT, 1.5);
        }
        if ($o['sign']) {
            $pdf->signatures($signers, $family->city);
        }

        return $pdf->Output('S');
    }

    /** Tinggi baris dalam mm untuk ukuran huruf dalam pt. */
    private function lh(?float $size = null): float
    {
        return ($size ?? $this->size) * 0.3528 * 1.4;
    }

    private function usable(): float
    {
        return $this->w - $this->lMargin - $this->rMargin;
    }

    private function enc(string $s): string
    {
        return $this->unicode ? $s : (string) iconv('UTF-8', 'CP1252//TRANSLIT//IGNORE', $s);
    }

    private function font(bool $bold = false, ?float $size = null, array $color = self::INK): void
    {
        $this->SetFont($this->family, $bold ? 'B' : '', $size ?? $this->size);
        $this->SetTextColor(...$color);
    }

    /** Lebar tulisan pada ukuran 10 pt, disimpan karena banyak kata berulang. */
    private function measure(string $s, bool $bold, ?float $size = null): float
    {
        $key = ($bold ? 'b' : 'r').$s;
        if (! isset($this->measured[$key])) {
            $this->font($bold, 10);
            $this->measured[$key] = $this->GetStringWidth($this->enc($s));
        }

        return $this->measured[$key] * ($size ?? $this->size) / 10;
    }

    /** @return string[] baris yang muat pada lebar tertentu */
    private function wrap(string $text, float $width, bool $bold, ?float $size = null): array
    {
        $lines = [];
        $line = '';
        foreach (preg_split('/\s+/u', trim($text)) as $word) {
            // Kata yang lebih panjang dari kolomnya dipotong per huruf.
            while ($this->measure($word, $bold, $size) > $width && mb_strlen($word) > 1) {
                $cut = mb_strlen($word) - 1;
                while ($cut > 1 && $this->measure(mb_substr($word, 0, $cut), $bold, $size) > $width) {
                    $cut--;
                }
                if ($line !== '') {
                    $lines[] = $line;
                    $line = '';
                }
                $lines[] = mb_substr($word, 0, $cut);
                $word = mb_substr($word, $cut);
            }
            $try = $line === '' ? $word : "$line $word";
            if ($line !== '' && $this->measure($try, $bold, $size) > $width) {
                $lines[] = $line;
                $line = $word;
            } else {
                $line = $try;
            }
        }
        $lines[] = $line;

        return $lines;
    }

    private function fits(float $height): bool
    {
        return $this->GetY() + $height <= $this->h - $this->bMargin;
    }

    public function Footer(): void
    {
        // Nomor halaman menempati margin bawah; pada margin sangat tipis tetap 4 mm dari tepi.
        $size = max(6, min(8, $this->size * 0.8));
        $this->SetY(-max(4 + $this->lh($size), $this->bMargin * 0.6));
        $this->font(false, $size, self::SOFT);
        $this->Cell($this->usable() * 0.7, $this->lh($size), $this->enc($this->footerText));
        $this->Cell($this->usable() * 0.3, $this->lh($size), 'Halaman '.$this->PageNo().' dari {nb}', 0, 0, 'R');
    }

    private function centered(string $text, bool $bold, float $size, array $color = self::INK): void
    {
        foreach ($this->wrap($text, $this->usable(), $bold, $size) as $line) {
            $this->font($bold, $size, $color);
            $this->Cell(0, $this->lh($size), $this->enc($line), 0, 1, 'C');
        }
    }

    private function heading(array $report, Household $family): void
    {
        $this->AddPage();
        $this->centered($family->name, true, $this->size * 1.15);
        if ($place = implode(', ', array_filter([$family->address, $family->city]))) {
            $this->centered($place, false, $this->size * 0.9, self::SOFT);
        }
        $this->centered($report['title'], true, $this->size * 1.6);
        if ($report['subtitle']) {
            $this->centered($report['subtitle'].' (dalam '.config('finance.symbol').')', false, $this->size, self::SOFT);
        }
        $this->Ln($this->lh() * 0.8);
    }

    private function paragraph(string $text, float $size, array $color = self::INK, float $gap = 0, bool $bold = false, float $indent = 0): void
    {
        $this->Ln($gap);
        foreach ($this->wrap($text, $this->usable() - $indent, $bold, $size) as $line) {
            if (! $this->fits($this->lh($size))) {
                $this->AddPage();
            }
            $this->font($bold, $size, $color);
            $this->SetX($this->lMargin + $indent);
            $this->Cell(0, $this->lh($size), $this->enc($line), 0, 1);
        }
    }

    private function notes(array $rows): void
    {
        foreach ($rows as $i => $row) {
            if (! $this->fits($this->lh() * 3)) {
                $this->AddPage();
            }
            $this->paragraph(($i + 1).'. '.$row['cells'][0], $this->size, self::INK, $i ? 2 : 0, true);
            $this->paragraph($row['cells'][1], $this->size, self::INK, 0, false, $this->size * 0.5);
        }
    }

    private static function isBold(string $kind): bool
    {
        return in_array($kind, ['head', 'sub', 'group', 'total', 'grand']);
    }

    private static function isNumeric(string $type): bool
    {
        return in_array($type, ['money', 'number']);
    }

    /** Jarak kiri dan kanan di dalam sel. */
    private function pad(): float
    {
        return $this->size * 0.12;
    }

    private function indent(array $row): float
    {
        return max(0, $row['indent'] - 1) * $this->size * 0.35;
    }

    /** Hitung lebar kolom; huruf diperkecil setengah poin sampai tabel muat. */
    private function layout(array $rows): void
    {
        for (; ; $this->size -= 0.5) {
            $pad = 2 * $this->pad();
            $natural = $least = [];
            foreach ($this->columns as $i => $c) {
                $words = array_map(fn ($w) => $this->measure($w, true), preg_split('/\s+/', $c['label']));
                $least[$i] = max($words) + $pad;
                $natural[$i] = $this->measure($c['label'], true) + $pad;
                $longest = 0;
                foreach ($rows as $r) {
                    $text = $r['texts'][$i];
                    // Judul bagian boleh melewati kolomnya karena sel di kanannya kosong.
                    if ($text === '' || ($r['kind'] === 'head' && $c['type'] === 'text')) {
                        continue;
                    }
                    $w = $this->measure($text, self::isBold($r['kind'])) + $pad + ($c['type'] === 'text' ? $this->indent($r) : 0);
                    $longest = max($longest, $w);
                }
                $natural[$i] = max($natural[$i], $longest);
                $least[$i] = $c['type'] === 'text' ? max($least[$i], min($longest, $this->size * 2.6)) : max($least[$i], $longest);
            }
            $room = $this->usable();
            if (array_sum($least) <= $room || $this->size <= self::MIN_SIZE) {
                break;
            }
        }
        if (array_sum($natural) <= $room) {
            // Kolom angka diberi ruang napas dulu, sisanya untuk kolom teks.
            $numeric = array_filter($natural, fn ($w, $i) => self::isNumeric($this->columns[$i]['type']), ARRAY_FILTER_USE_BOTH);
            $share = $numeric ? min(0.35, ($room - array_sum($natural)) / 2 / array_sum($numeric)) : 0;
            foreach ($numeric as $i => $w) {
                $natural[$i] += $w * $share;
            }
            $grow = array_filter($natural, fn ($w, $i) => $this->columns[$i]['type'] === 'text', ARRAY_FILTER_USE_BOTH) ?: $natural;
            $extra = $room - array_sum($natural);
            $total = array_sum($grow);
            foreach ($grow as $i => $w) {
                $natural[$i] += $extra * $w / $total;
            }
            $this->widths = $natural;

            return;
        }
        $want = array_sum($natural) - array_sum($least);
        $extra = max(0, $room - array_sum($least));
        foreach ($least as $i => $w) {
            $least[$i] = $w + ($want > 0 ? $extra * ($natural[$i] - $w) / $want : 0);
        }
        $scale = min(1, $room / array_sum($least));
        $this->widths = array_map(fn ($w) => $w * $scale, $least);
    }

    private function columnHeads(): void
    {
        $cells = array_map(fn ($c, $w) => $this->wrap($c['label'], $w - 2 * $this->pad(), true), $this->columns, $this->widths);
        $height = max(array_map('count', $cells)) * $this->lh() + $this->size * 0.12;
        $y = $this->GetY();
        $x = $this->lMargin;
        $this->SetFillColor(11, 23, 48);
        $this->Rect($x, $y, $this->usable(), $height, 'F');
        foreach ($cells as $i => $lines) {
            $this->font(true, null, [255, 255, 255]);
            foreach ($lines as $n => $line) {
                $this->SetXY($x + $this->pad(), $y + $this->size * 0.06 + $n * $this->lh());
                $this->Cell($this->widths[$i] - 2 * $this->pad(), $this->lh(), $this->enc($line), 0, 0, self::isNumeric($this->columns[$i]['type']) ? 'R' : 'L');
            }
            $x += $this->widths[$i];
        }
        $this->SetXY($this->lMargin, $y + $height);
    }

    private function table(array $report): void
    {
        if (! $report['rows']) {
            $this->centered('Belum ada data pada periode ini.', false, $this->size, self::SOFT);

            return;
        }
        $this->columns = $report['columns'];
        $rows = array_map(fn ($r) => $r + ['texts' => array_map(fn ($c, $i) => Cell::text($r['cells'][$i] ?? null, $c['type']), $this->columns, array_keys($this->columns))], $report['rows']);
        $this->layout($rows);
        $this->columnHeads();
        foreach ($rows as $n => $r) {
            $this->tableRow($r, $rows[$n + 1]['kind'] ?? null);
        }
    }

    private function tableRow(array $r, ?string $next): void
    {
        $bold = self::isBold($r['kind']);
        $labelAt = null;
        $cells = [];
        foreach ($this->columns as $i => $c) {
            $isLabel = $labelAt === null && $c['type'] === 'text' && $r['texts'][$i] !== '';
            if ($isLabel) {
                $labelAt = $i;
            }
            $width = $this->widths[$i] - 2 * $this->pad() - ($isLabel ? $this->indent($r) : 0);
            if ($r['kind'] === 'head' && $isLabel) {
                $width = array_sum(array_slice($this->widths, $i)) - 2 * $this->pad();
            }
            $cells[$i] = $c['type'] === 'text' ? $this->wrap($r['texts'][$i], $width, $bold) : [$r['texts'][$i]];
        }
        $gap = $r['kind'] === 'head' ? $this->lh() * 0.6 : ($r['kind'] === 'sub' ? $this->lh() * 0.25 : 0);
        $height = max(array_map('count', $cells)) * $this->lh() + $this->size * 0.06;
        // Judul tidak ditinggal sendirian di dasar halaman.
        $keep = in_array($r['kind'], ['head', 'sub']) ? $this->lh() * 3 : 0;
        if (! $this->fits($gap + $height + $keep)) {
            $this->AddPage();
            $this->columnHeads();
            $gap = 0;
        }
        $y = $this->GetY() + $gap;
        $x = $this->lMargin;
        if ($r['kind'] === 'grand') {
            $this->SetFillColor(232, 239, 253);
            $this->Rect($x, $y, $this->usable(), $height, 'F');
        }
        $this->SetDrawColor(...($r['kind'] === 'total' || $r['kind'] === 'grand' ? [110, 130, 165] : [222, 229, 240]));
        $this->SetLineWidth(0.15);
        foreach ($cells as $i => $lines) {
            $in = $i === $labelAt ? $this->indent($r) : 0;
            $num = self::isNumeric($this->columns[$i]['type']);
            foreach ($lines as $n => $line) {
                if ($line === '') {
                    continue;
                }
                $this->font($bold, null, $r['kind'] === 'sub' ? self::SOFT : self::INK);
                $this->SetXY($x + $this->pad() + $in, $y + $this->size * 0.03 + $n * $this->lh());
                $this->Cell($this->widths[$i] - 2 * $this->pad() - $in, $this->lh(), $this->enc($line), 0, 0, $num ? 'R' : 'L');
            }
            $x += $this->widths[$i];
        }
        if (in_array($r['kind'], ['total', 'grand'])) {
            $this->Line($this->lMargin, $y, $this->lMargin + $this->usable(), $y);
        }
        if (! in_array($r['kind'], ['head', 'sub']) && $next !== 'total' && $next !== 'grand') {
            $this->Line($this->lMargin, $y + $height, $this->lMargin + $this->usable(), $y + $height);
        }
        $this->SetXY($this->lMargin, $y + $height);
    }

    private function signatures(array $signers, ?string $city): void
    {
        $size = $this->size;
        $height = $this->lh($size) * 8;
        if (! $this->fits($height)) {
            $this->AddPage();
        }
        $this->Ln($this->lh() * 1.2);
        $width = $this->usable() / max(1, count($signers));
        $this->font();
        $this->Cell(0, $this->lh(), $this->enc(($city ? "$city, " : '').Carbon::now()->translatedFormat('j F Y')), 0, 1, 'R');
        $y = $this->GetY() + $this->lh() * 0.4;
        foreach ($signers as $i => [$role, $name]) {
            $this->font();
            $this->SetXY($this->lMargin + $i * $width, $y);
            $this->Cell($width, $this->lh(), $this->enc($role), 0, 0, 'C');
            $this->font(true);
            $this->SetXY($this->lMargin + $i * $width, $y + $this->lh() * 4.5);
            $this->Cell($width, $this->lh(), $this->enc($name ?: '(                              )'), 0, 0, 'C');
        }
        $this->SetXY($this->lMargin, $y + $this->lh() * 5.5);
    }
}
