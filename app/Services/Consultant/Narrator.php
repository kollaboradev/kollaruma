<?php

namespace App\Services\Consultant;

use Anthropic\Client;
use App\Models\Household;
use App\Support\Labels;
use App\Support\Tenant;
use GuzzleHttp\Client as Guzzle;
use Illuminate\Support\Facades\Cache;
use Illuminate\Support\Facades\Crypt;
use Illuminate\Support\Facades\Log;
use Throwable;

/**
 * Penjelasan konsultan yang disusun AI. AI hanya merangkai kalimat: angkanya berasal dari Ratios dan Advisor,
 * dan jawaban yang memuat angka lain ditolak. Bila gagal, tampilan memakai kalimat berbasis aturan.
 */
class Narrator
{
    private const SYSTEM = <<<'T'
        Anda konsultan keuangan keluarga senior di Indonesia. Anda menerima ringkasan hasil hitungan sebuah aplikasi dalam JSON dan menuliskan penjelasannya untuk pemilik data.

        Isi jawaban:
        - kesimpulan: 2 sampai 3 kalimat. Mulai dari keadaan sekarang, lalu masalah terpenting atau hal yang sudah baik.
        - penyebab: 1 sampai 3 kalimat yang menghubungkan beberapa rasio, sehingga pembaca paham mengapa keadaannya begitu.
        - langkah: satu penjelasan untuk tiap butir di "prioritas", dengan "nomor" yang sama. Jelaskan mengapa langkah itu sekarang dan bagaimana memulainya, 1 sampai 2 kalimat.
        - penutup: 1 kalimat yang menguatkan tanpa berlebihan.

        Aturan angka: tulis hanya angka yang ada di JSON, dengan penulisan persis sama, memakai angka bukan huruf. Jangan menjumlahkan, membulatkan, atau memperkirakan angka baru. Bila ragu, jelaskan tanpa angka.

        Gaya: bahasa Indonesia yang hangat, jelas, tegas, dan tidak menghakimi. Jelaskan istilah teknis dengan bahasa sehari-hari. Sebut perkiraan sebagai perkiraan. Tulis teks biasa tanpa markdown.

        Batasan: jangan menjanjikan keuntungan, jangan menyebut produk, saham, atau merek, dan jangan menyarankan utang baru untuk menutup utang konsumtif. Jangan mengubah urutan prioritas atau menambah saran bernominal. Bila "kritis" bernilai true, sarankan negosiasi dengan kreditur dan konsultasi dengan perencana keuangan bersertifikat.
        T;

    public function enabled(): bool
    {
        return config('analysis_ai.enabled') && config('analysis_ai.key');
    }

    private function key(Household $home, array $payload): string
    {
        return 'analysis-ai:'.$home->id.':'.Tenant::userId().':'.Tenant::scope().':'.hash('sha256', json_encode([config('analysis_ai.model'), $payload]));
    }

    private function open(?string $saved): ?array
    {
        return $saved ? Crypt::decrypt($saved) : null;
    }

    /** Penjelasan yang sudah pernah dibuat untuk angka yang sama persis. */
    public function saved(Household $home, Consultant $c): ?array
    {
        return $this->enabled() ? $this->open(Cache::get($this->key($home, self::payload($c)))) : null;
    }

    /** Minta penjelasan baru. null berarti gagal dan alasannya sudah dicatat di log tanpa data pengguna. */
    public function write(Household $home, Consultant $c): ?array
    {
        if (! $this->enabled()) {
            return null;
        }
        $payload = self::payload($c);
        try {
            $answer = $this->check($this->ask($payload), $payload);
        } catch (Throwable $e) {
            Log::warning('Penjelasan AI gagal, memakai teks berbasis aturan.', ['jenis' => $e::class, 'alasan' => $e instanceof RejectedAnswer ? $e->getMessage() : null]);

            return null;
        }
        Cache::put($this->key($home, $payload), Crypt::encrypt($answer), now()->addDays(30));

        return $answer;
    }

    /**
     * Ringkasan untuk AI: hanya hasil hitungan. Nama orang, rekening, utang, kategori, dan tujuan tidak disertakan,
     * karena pengguna bisa menulis apa saja di sana.
     */
    public static function payload(Consultant $c): array
    {
        $status = ['good' => 'sehat', 'watch' => 'waspada', 'bad' => 'bahaya', 'info' => 'informasi'];
        $p = $c->now->f['profile'];
        $debts = $c->now->f['debts'];
        usort($debts, fn ($a, $b) => $b['balance'] <=> $a['balance']);
        $spend = $c->now->f['spend'] ?? [];
        arsort($spend);

        return [
            'skor' => $c->now->score['value'], 'kategori' => $c->now->score['name'], 'kritis' => $c->advisor->critical, 'kelengkapan_data' => $c->complete['percent'].'%', 'bulan_data' => $c->now->f['months'],
            'keadaan' => array_filter(['status' => Labels::MARITAL[$p['marital'] ?? ''] ?? null, 'jumlah_tanggungan' => $p['dependants'], 'penghasilan' => ['fixed' => 'tetap', 'variable' => 'tidak tetap'][$p['income_type'] ?? ''] ?? null], fn ($v) => $v !== null),
            'arus_kas_per_bulan' => array_map('money', array_filter(['pemasukan_rutin' => $c->now->sum['income'], 'pengeluaran_termasuk_cicilan' => $c->now->sum['outgo'], 'sisa' => $c->now->sum['surplus']], fn ($v) => $v !== null)),
            'pengeluaran_per_kelompok' => array_combine(array_map(fn ($k) => Labels::CLASSES['expense'][$k], array_keys($spend)), array_map('money', $spend)),
            'rasio' => array_values(array_map(fn ($r) => array_filter(['nama' => $r['name'], 'nilai' => $r['text'], 'status' => $status[$r['status']], 'batas_sehat' => $r['target'], 'selisih_ke_sehat' => $r['gap'] > 0 ? money($r['gap']) : null, 'tren' => $r['trend']['text'] ?? null]),
                array_filter($c->ratios, fn ($r) => isset($status[$r['status']])))),
            'utang' => array_map(fn ($d) => ['jenis' => Labels::DEBT[$d['type']], 'sisa' => money($d['balance']), 'bunga_per_tahun' => qty($d['apr'], 2).'%', 'cicilan_per_bulan' => money($d['pay'])], array_slice($debts, 0, 5)),
            'prioritas' => array_map(fn ($i, $n) => array_filter(['nomor' => $n + 1, 'langkah' => $i['label'], 'nominal' => $i['money'], 'waktu' => $i['when'], 'kesulitan' => $i['difficulty'],
                'dampak' => implode('; ', array_map(fn ($x) => "{$x['name']} {$x['from']} menjadi {$x['to']}", $i['impact'])) ?: null]), $top = array_slice($c->advisor->items, 0, $c->config['advice']['top']), array_keys($top)),
        ];
    }

    /** Panggilan ke API Claude. Dipisah supaya bisa diganti saat pengujian. */
    protected function ask(array $payload): array
    {
        $text = ['type' => 'string'];
        $client = new Client(apiKey: config('analysis_ai.key'), requestOptions: ['transporter' => new Guzzle(['timeout' => config('analysis_ai.timeout')]), 'maxRetries' => 1]);
        $message = $client->messages->create(
            model: config('analysis_ai.model'),
            maxTokens: 16000,
            system: self::SYSTEM,
            messages: [['role' => 'user', 'content' => json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES)]],
            outputConfig: ['effort' => config('analysis_ai.effort'), 'format' => ['type' => 'json_schema', 'schema' => [
                'type' => 'object', 'additionalProperties' => false, 'required' => ['kesimpulan', 'penyebab', 'langkah', 'penutup'],
                'properties' => ['kesimpulan' => $text, 'penyebab' => $text, 'penutup' => $text, 'langkah' => ['type' => 'array', 'items' => [
                    'type' => 'object', 'additionalProperties' => false, 'required' => ['nomor', 'penjelasan'], 'properties' => ['nomor' => ['type' => 'integer'], 'penjelasan' => $text],
                ]]],
            ]]],
        );
        if ($message->stopReason !== 'end_turn') {
            throw new RejectedAnswer('berhenti: '.$message->stopReason);
        }
        foreach (array_reverse($message->content) as $block) {
            if ($block->type === 'text') {
                return json_decode($block->text, true, 8, JSON_THROW_ON_ERROR);
            }
        }
        throw new RejectedAnswer('jawaban kosong');
    }

    /**
     * Terima jawaban hanya bila bentuknya benar dan setiap angkanya ada di ringkasan.
     *
     * @return array{kesimpulan:string, penyebab:string, langkah:array<int,string>, penutup:string}
     */
    public function check(array $answer, array $payload): array
    {
        $clean = [];
        foreach (['kesimpulan', 'penyebab', 'penutup'] as $k) {
            $clean[$k] = is_string($answer[$k] ?? null) ? trim($answer[$k]) : '';
        }
        $clean['langkah'] = [];
        foreach (is_array($answer['langkah'] ?? null) ? $answer['langkah'] : [] as $s) {
            if (is_int($s['nomor'] ?? null) && is_string($s['penjelasan'] ?? null) && $s['nomor'] >= 1 && $s['nomor'] <= count($payload['prioritas'])) {
                $clean['langkah'][$s['nomor']] = trim($s['penjelasan']);
            }
        }
        if ($clean['kesimpulan'] === '' || mb_strlen(implode('', [$clean['kesimpulan'], $clean['penyebab'], $clean['penutup'], ...$clean['langkah']])) > 4000) {
            throw new RejectedAnswer('bentuk jawaban tidak sesuai');
        }
        $known = array_flip(self::numbers(json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES)));
        $text = implode(' ', [$clean['kesimpulan'], $clean['penyebab'], $clean['penutup'], ...$clean['langkah']]);
        foreach (self::numbers($text) as $n) {
            if (! isset($known[$n])) {
                throw new RejectedAnswer('memuat angka di luar hitungan');
            }
        }
        // Angka yang ditulis dengan huruf tidak bisa dicocokkan, jadi ikut ditolak.
        if (preg_match('/\b(puluh|belas|ratus|ribu|seribu|juta|sejuta|miliar|triliun|setengah|separuh|sepertiga|seperempat|kali lipat|persen)\b/iu', $text)) {
            throw new RejectedAnswer('memuat angka dalam huruf');
        }
        if (preg_match('/\b(dijamin|pasti untung|pasti naik|tanpa risiko)\b/iu', $text)) {
            throw new RejectedAnswer('menjanjikan keuntungan');
        }

        return $clean;
    }

    /** @return string[] angka beserta satuannya: Rp1.500.000, 12,5%, atau 9 */
    private static function numbers(string $text): array
    {
        preg_match_all('/(?:-?Rp\s?)?\d+(?:[.,]\d+)*\s?%?/u', $text, $m);

        return array_map(fn ($n) => str_replace(' ', '', $n), $m[0]);
    }
}
