<?php

namespace App\Support;

/** Penulis .xlsx kecil tanpa ekstensi zip: satu lembar per laporan, angka tetap berupa angka. */
class Xlsx
{
    private const HEADER = 1;

    private const TITLE = 2;

    /** Urutan gaya: teks, uang, angka, tanggal; masing-masing biasa lalu tebal. */
    private const STYLES = ['text' => [0, 3], 'code' => [0, 3], 'money' => [4, 5], 'number' => [6, 7], 'date' => [8, 9]];

    /** @param array<int, array> $reports hasil Reports::make */
    public static function build(array $reports): string
    {
        $files = [];
        $sheets = $rels = $types = '';
        foreach (array_values($reports) as $i => $r) {
            $n = $i + 1;
            $files["xl/worksheets/sheet$n.xml"] = self::sheet($r);
            $name = self::esc(mb_substr(trim(str_replace(['Laporan ', ' atas laporan keuangan', ' keluarga', '/', ':', '?', '*', '[', ']', '\\'], '', $r['title'])), 0, 31));
            $sheets .= '<sheet name="'.mb_strtoupper(mb_substr($name, 0, 1)).mb_substr($name, 1)."\" sheetId=\"$n\" r:id=\"rId$n\"/>";
            $rels .= "<Relationship Id=\"rId$n\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet$n.xml\"/>";
            $types .= "<Override PartName=\"/xl/worksheets/sheet$n.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>";
        }
        $head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
        $main = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"';
        $relNs = 'http://schemas.openxmlformats.org/package/2006/relationships';
        $doc = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
        $files['[Content_Types].xml'] = "$head<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>$types</Types>";
        $files['_rels/.rels'] = "$head<Relationships xmlns=\"$relNs\"><Relationship Id=\"rId1\" Type=\"$doc/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>";
        $files['xl/workbook.xml'] = "$head<workbook $main xmlns:r=\"$doc\"><sheets>$sheets</sheets></workbook>";
        $files['xl/_rels/workbook.xml.rels'] = "$head<Relationships xmlns=\"$relNs\">$rels<Relationship Id=\"rIdS\" Type=\"$doc/styles\" Target=\"styles.xml\"/></Relationships>";
        $files['xl/styles.xml'] = "$head<styleSheet $main>".self::styles().'</styleSheet>';

        return self::zip($files);
    }

    private static function styles(): string
    {
        $xf = fn (int $fmt, int $font, int $fill = 0, string $extra = '') => "<xf numFmtId=\"$fmt\" fontId=\"$font\" fillId=\"$fill\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\" applyFont=\"1\" applyFill=\"1\" applyAlignment=\"1\">$extra</xf>";
        $wrap = '<alignment vertical="top" wrapText="1"/>';
        $cells = [$xf(0, 0, 0, $wrap), $xf(0, 2, 2, '<alignment vertical="center" wrapText="1"/>'), $xf(0, 3), $xf(0, 1, 0, $wrap), $xf(164, 0), $xf(164, 1), $xf(165, 0), $xf(165, 1), $xf(166, 0, 0, '<alignment horizontal="left"/>'), $xf(166, 1, 0, '<alignment horizontal="left"/>')];
        $font = fn (string $x, int $size = 11) => "<font>$x<sz val=\"$size\"/><name val=\"Calibri\"/></font>";

        return '<numFmts count="3"><numFmt numFmtId="164" formatCode="#,##0;(#,##0);&quot;-&quot;"/><numFmt numFmtId="165" formatCode="#,##0.####"/><numFmt numFmtId="166" formatCode="dd/mm/yyyy"/></numFmts>'
            .'<fonts count="4">'.$font('').$font('<b/>').'<font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>'.$font('<b/>', 14).'</fonts>'
            .'<fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FF0B1730"/></patternFill></fill></fills>'
            .'<borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
            .'<cellXfs count="'.count($cells).'">'.implode('', $cells).'</cellXfs>';
    }

    private static function sheet(array $r): string
    {
        $cols = '';
        foreach ($r['columns'] as $i => $c) {
            $width = ['code' => 10, 'money' => 20, 'number' => 14, 'date' => 14][$c['type']] ?? ($r['slug'] === 'catatan' ? [28, 100][$i] : max(16, min(48, self::widest($r, $i))));
            $cols .= '<col min="'.($i + 1).'" max="'.($i + 1)."\" width=\"$width\" customWidth=\"1\"/>";
        }
        $rows = self::xmlRow(1, [[$r['title'], 'text', self::TITLE]]).($r['subtitle'] ? self::xmlRow(2, [[$r['subtitle'], 'text', 0]]) : '');
        $rows .= self::xmlRow(4, array_map(fn ($c) => [$c['label'], 'text', self::HEADER], $r['columns']));
        $n = 5;
        foreach ($r['rows'] as $row) {
            $bold = in_array($row['kind'], ['head', 'sub', 'group', 'total', 'grand']) ? 1 : 0;
            $cells = [];
            foreach ($row['cells'] as $i => $v) {
                $type = $r['columns'][$i]['type'];
                if ($type === 'text' && $row['indent'] && is_string($v) && $v !== '') {
                    $v = str_repeat('   ', $row['indent'] - 1).$v;
                }
                $cells[] = [$v, $type, self::STYLES[$type][$bold]];
            }
            $rows .= self::xmlRow($n++, $cells);
        }
        foreach ($r['notes'] as $note) {
            $rows .= '<row r="'.(++$n).'"><c r="A'.$n.'" t="inlineStr"><is><t xml:space="preserve">'.self::esc($note).'</t></is></c></row>';
        }

        return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetPr><pageSetUpPr fitToPage="1"/></sheetPr><sheetViews><sheetView workbookViewId="0" showGridLines="0"><pane ySplit="4" topLeftCell="A5" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>'
            ."<cols>$cols</cols><sheetData>$rows</sheetData>".'<pageSetup paperSize="9" orientation="'.(count($r['columns']) > 5 ? 'landscape' : 'portrait').'" fitToHeight="0"/></worksheet>';
    }

    private static function widest(array $r, int $i): int
    {
        return 4 + max([0, ...array_map(fn ($row) => is_string($row['cells'][$i] ?? null) ? mb_strlen($row['cells'][$i]) + 3 * $row['indent'] : 0, $r['rows'])]);
    }

    private static function xmlRow(int $n, array $cells): string
    {
        $xml = '';
        foreach ($cells as $i => [$v, $type, $style]) {
            if ($v === null || $v === '') {
                continue;
            }
            $ref = chr(65 + $i).$n;
            if ($type === 'date' && is_string($v)) {
                $v = (int) round((strtotime("$v UTC") / 86400) + 25569);
            }
            $xml .= is_string($v)
                ? "<c r=\"$ref\" s=\"$style\" t=\"inlineStr\"><is><t xml:space=\"preserve\">".self::esc($v).'</t></is></c>'
                : "<c r=\"$ref\" s=\"$style\"><v>".json_encode($v).'</v></c>';
        }

        return "<row r=\"$n\">$xml</row>";
    }

    private static function esc(string $s): string
    {
        return htmlspecialchars(preg_replace('/[\x00-\x08\x0B\x0C\x0E-\x1F]/', '', $s), ENT_XML1 | ENT_QUOTES, 'UTF-8');
    }

    public static function zip(array $files): string
    {
        $body = $index = '';
        foreach ($files as $name => $data) {
            $packed = gzdeflate($data);
            // Tanda bit 11: nama berkas UTF-8. 0x5821 = 1 Januari 2024, tanggal tetap.
            $meta = pack('vvvvvVVVvv', 20, 0x0800, 8, 0, 0x5821, crc32($data), strlen($packed), strlen($data), strlen($name), 0);
            $index .= "PK\x01\x02".pack('v', 20).$meta.pack('vvvVV', 0, 0, 0, 0, strlen($body)).$name;
            $body .= "PK\x03\x04".$meta.$name.$packed;
        }

        return $body.$index."PK\x05\x06".pack('vvvvVVv', 0, 0, count($files), count($files), strlen($index), strlen($body), 0);
    }
}
