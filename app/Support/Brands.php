<?php

namespace App\Support;

use App\Models\Account;

/**
 * Bank, e-wallet, penerbit kartu kredit, dan paylater di Indonesia beserta warnanya.
 * Penandanya huruf biasa: logo mereka adalah merek terdaftar dan tidak disertakan di sini.
 * Pengguna bisa memasang gambar logonya sendiri pada tiap rekening.
 */
class Brands
{
    /** nama => [jenis, warna, warna huruf, huruf penanda, pola penulisan lain]. Urutannya dipakai di pilihan rekening. */
    public const LIST = [
        'BCA' => ['bank cc', '#0061bc', '#ffffff', 'BCA', 'bca|bank central asia'],
        'Mandiri' => ['bank cc', '#fdb515', '#003d79', 'MDR', 'mandiri|livin'],
        'BRI' => ['bank cc', '#00529c', '#ffffff', 'BRI', 'bri|brimo|bank rakyat indonesia'],
        'BNI' => ['bank cc', '#f15a23', '#ffffff', 'BNI', 'bni|wondr'],
        'BSI' => ['bank cc', '#00a39d', '#ffffff', 'BSI', 'bsi|byond|bank syariah indonesia'],
        'BTN' => ['bank cc', '#015bfd', '#ffffff', 'BTN', 'btn'],
        'CIMB Niaga' => ['bank cc', '#ed3024', '#ffffff', 'CB', 'cimb|cimb niaga|octo'],
        'Bank Jago' => ['bank', '#fdaf27', '#2b1c00', 'JG', 'jago|bank jago'],
        'SeaBank' => ['bank', '#ea5f00', '#ffffff', 'SB', 'sea[ -]?bank'],
        'Jenius' => ['bank', '#00a4de', '#00202c', 'JN', 'jenius'],
        'blu by BCA Digital' => ['bank', '#33cdcf', '#062b2c', 'blu', 'blu|blu by bca digital|bca digital'],
        'Neo Commerce' => ['bank', '#ffbe00', '#020202', 'NEO', 'neo|neo commerce|neobank|bnc'],
        'Superbank' => ['bank', '#afee01', '#012a31', 'SPR', 'super[ -]?bank'],
        'Krom' => ['bank', '#6936d3', '#ffffff', 'KRM', 'krom|krom bank'],
        'Allo Bank' => ['bank', '#ffbc25', '#282828', 'AL', 'allo|allo bank'],
        'Bank Aladin Syariah' => ['bank', '#1b21cc', '#ffffff', 'AD', 'aladin|bank aladin syariah'],
        'Permata' => ['bank cc', '#0064ff', '#ffffff', 'PMT', 'permata'],
        'Danamon' => ['bank cc', '#ef9826', '#2b1600', 'DNM', 'danamon'],
        'OCBC' => ['bank cc', '#d10a10', '#ffffff', 'OC', 'ocbc'],
        'Panin' => ['bank cc', '#007dc5', '#ffffff', 'PNN', 'panin'],
        'Maybank' => ['bank cc', '#ffc600', '#231f20', 'MB', 'maybank'],
        'Bank Mega' => ['bank cc', '#fa9d1c', '#2b1600', 'MG', 'mega|bank mega'],
        'Mega Syariah' => ['bank cc', '#fa9d1c', '#2b1600', 'MGS', 'mega syariah|bank mega syariah'],
        'Sinarmas' => ['bank cc', '#ed1d24', '#ffffff', 'SM', 'sinarmas'],
        'SMBC Indonesia' => ['bank cc', '#c3d451', '#134939', 'SMB', 'smbc|smbc indonesia|btpn'],
        'UOB' => ['bank cc', '#002469', '#ffffff', 'UOB', 'uob'],
        'HSBC' => ['bank cc', '#db0011', '#ffffff', 'HS', 'hsbc'],
        'DBS / digibank' => ['bank cc', '#eb1b23', '#ffffff', 'DBS', 'dbs|digibank|dbs / digibank'],
        'KB Bank' => ['bank cc', '#fcaf16', '#10182b', 'KB', 'kb bank|kb bukopin|bukopin'],
        'Mayapada' => ['bank cc', '#ea292c', '#ffffff', 'MYP', 'mayapada'],
        'MNC Bank' => ['bank cc', '#122448', '#f0c566', 'MNC', 'mnc|mnc bank|motion ?bank'],
        'ICBC' => ['bank cc', '#c7000b', '#ffffff', 'ICB', 'icbc'],
        'QNB' => ['bank cc', '#7a1a52', '#ffffff', 'QNB', 'qnb'],
        'BCA Syariah' => ['bank', '#00a6b5', '#10182b', 'BCS', 'bca syariah'],
        'Bank Muamalat' => ['bank', '#420655', '#ffffff', 'MU', 'muamalat|bank muamalat'],
        'Bank Syariah Nasional' => ['bank', '#006747', '#ffffff', 'BSN', 'bsn|bank syariah nasional|btn syariah'],
        'BTPN Syariah' => ['bank', '#f58220', '#10182b', 'BTS', 'btpn syariah'],
        'Panin Dubai Syariah' => ['bank', '#007dc5', '#ffffff', 'PDS', 'panin dubai syariah'],
        'Bank Nano Syariah' => ['bank', '#002657', '#ffffff', 'NN', 'nano syariah|bank nano syariah'],
        'Bank Raya' => ['bank', '#ff6400', '#10182b', 'RY', 'bank raya'],
        'hibank' => ['bank', '#036a80', '#ffffff', 'hi', 'hibank'],
        'Bank Saqu' => ['bank', '#ff5564', '#10182b', 'SQ', 'saqu|bank saqu'],
        'LINE Bank' => ['bank', '#00d200', '#10182b', 'LB', 'line ?bank'],
        'Bank Amar' => ['bank', '#239bd7', '#10182b', 'AM', 'bank amar|amar bank'],
        'Nobu Bank' => ['bank', '#e20613', '#ffffff', 'NB', 'nobu|nobu bank'],
        'Bank Sampoerna' => ['bank', '#a3822e', '#ffffff', 'SMP', 'bank sampoerna'],
        'Bank Mandiri Taspen' => ['bank', '#f6ad02', '#003d79', 'MTP', 'mandiri taspen|bank mandiri taspen'],
        'Bank Mestika' => ['bank', '#282d68', '#ffffff', 'MST', 'mestika|bank mestika'],
        'Artha Graha' => ['bank', '#a28548', '#ffffff', 'AG', 'artha graha'],
        'Woori Saudara' => ['bank', '#0068ac', '#ffffff', 'WS', 'woori saudara|bank woori saudara'],
        'Hana Bank' => ['bank', '#008a8b', '#ffffff', 'HN', 'hana bank|keb hana'],
        'Shinhan Bank' => ['bank', '#0066b3', '#ffffff', 'SH', 'shinhan bank'],
        'Bank Maspion' => ['bank', '#ed1c24', '#ffffff', 'MSP', 'maspion|bank maspion'],
        'Bank Capital' => ['bank', '#c72127', '#ffffff', 'CAP', 'bank capital'],
        'Bank INA' => ['bank', '#c9252c', '#ffffff', 'INA', 'bank ina'],
        'OK Bank' => ['bank', '#faa61a', '#10182b', 'OK', 'ok bank'],
        'bjb' => ['bank', '#1b517e', '#ffffff', 'bjb', 'bjb|bank bjb'],
        'Bank Jakarta' => ['bank', '#ff3e17', '#ffffff', 'JKT', 'bank jakarta|bank dki'],
        'Bank Jateng' => ['bank', '#ed1c24', '#ffffff', 'JTG', 'bank jateng'],
        'Bank Jatim' => ['bank', '#d2272c', '#ffffff', 'JTM', 'bank jatim'],
        'BPD DIY' => ['bank', '#34368f', '#ffffff', 'DIY', 'bpd diy'],
        'Bank Banten' => ['bank', '#ec2127', '#ffffff', 'BTE', 'bank banten'],
        'Bank BPD Bali' => ['bank', '#8c8101', '#ffffff', 'BLI', 'bpd bali|bank bpd bali'],
        'Bank Sumut' => ['bank', '#f08519', '#10182b', 'SMT', 'bank sumut'],
        'Bank Nagari' => ['bank', '#e62129', '#ffffff', 'NGR', 'bank nagari'],
        'Bank Riau Kepri Syariah' => ['bank', '#f6a500', '#10182b', 'BRK', 'riau kepri|bank riau kepri syariah'],
        'Bank Sumsel Babel' => ['bank', '#4198ff', '#10182b', 'BSB', 'sumsel babel|bank sumsel babel'],
        'Bank Lampung' => ['bank', '#28317d', '#ffffff', 'LPG', 'bank lampung'],
        'Bank Jambi' => ['bank', '#c13439', '#ffffff', 'JMB', 'bank jambi'],
        'Bank Bengkulu' => ['bank', '#00923f', '#ffffff', 'BKL', 'bank bengkulu'],
        'Bank Aceh Syariah' => ['bank', '#00824a', '#ffffff', 'ACH', 'bank aceh|bank aceh syariah'],
        'Bank Kaltimtara' => ['bank', '#2a82c5', '#ffffff', 'KTT', 'kaltimtara|bank kaltimtara'],
        'Bank Kalsel' => ['bank', '#3156a5', '#ffffff', 'KLS', 'bank kalsel'],
        'Bank Kalbar' => ['bank', '#009b4c', '#ffffff', 'KLB', 'bank kalbar'],
        'Bank Kalteng' => ['bank', '#e62129', '#ffffff', 'KLT', 'bank kalteng'],
        'Bank Sulselbar' => ['bank', '#173766', '#ffffff', 'SSB', 'sulselbar|bank sulselbar'],
        'Bank SulutGo' => ['bank', '#014c8f', '#ffffff', 'SLG', 'sulutgo|bank sulutgo'],
        'Bank Sulteng' => ['bank', '#0383b0', '#ffffff', 'STG', 'bank sulteng'],
        'Bank Sultra' => ['bank', '#c58e10', '#10182b', 'STR', 'bank sultra'],
        'Bank NTB Syariah' => ['bank', '#008a44', '#ffffff', 'NTB', 'bank ntb|bank ntb syariah'],
        'Bank NTT' => ['bank', '#0093dd', '#10182b', 'NTT', 'bank ntt'],
        'Bank Maluku Malut' => ['bank', '#37489c', '#ffffff', 'MLK', 'maluku malut|bank maluku malut'],
        'Bank Papua' => ['bank', '#fecc1a', '#10182b', 'PPA', 'bank papua'],
        'GoPay' => ['ewallet', '#00aed6', '#00222b', 'GP', 'go[ -]?pay|gojek'],
        'OVO' => ['ewallet', '#5827d4', '#ffffff', 'OVO', 'ovo'],
        'DANA' => ['ewallet', '#118eea', '#ffffff', 'DN', 'dana'],
        'ShopeePay' => ['ewallet', '#ee4d2d', '#ffffff', 'SP', 'shopee(?:[ -]?pay)?'],
        'LinkAja' => ['ewallet', '#e82529', '#ffffff', 'LA', 'link ?aja'],
        'AstraPay' => ['ewallet', '#0045e5', '#ffffff', 'AP', 'astra ?pay'],
        'i.saku' => ['ewallet', '#00b0c3', '#00282d', 'IS', 'i[.]?saku'],
        'Flip' => ['ewallet', '#fd6542', '#2b0a00', 'FL', 'flip'],
        'DOKU' => ['ewallet', '#e2261d', '#ffffff', 'DK', 'doku'],
        'JakOne' => ['ewallet', '#b01f25', '#ffffff', 'JO', 'jakone'],
        'Pospay' => ['ewallet', '#ed6a1d', '#10182b', 'PS', 'pospay'],
        'PayPal' => ['ewallet', '#0070e0', '#ffffff', 'PP', 'paypal'],
        'e-money Mandiri' => ['ewallet', '#003d79', '#fdb515', 'eM', 'e-?money(?: mandiri)?|mandiri e-?money'],
        'Flazz BCA' => ['ewallet', '#0061bc', '#ffffff', 'FZ', 'flazz(?: bca)?'],
        'Brizzi BRI' => ['ewallet', '#00529c', '#ffffff', 'BZ', 'brizzi(?: bri)?'],
        'TapCash BNI' => ['ewallet', '#f15a23', '#ffffff', 'TC', 'tap ?cash(?: bni)?'],
        'Honest' => ['cc', '#1f2a37', '#ffffff', 'HO', 'honest(?: card)?'],
        'AEON Credit' => ['cc', '#673e89', '#ffffff', 'AE', 'aeon(?: credit)?'],
        'Shinhan Indo Finance' => ['cc', '#0066b3', '#ffffff', 'SH', 'shinhan indo finance'],
        'SPayLater' => ['paylater', '#ee4d2d', '#ffffff', 'SPL', 's[ -]?pay[ -]?later|shopee[ -]?pay[ -]?later'],
        'GoPay Later' => ['paylater', '#00aed6', '#00222b', 'GPL', 'go[ -]?pay[ -]?later|gojek pay[ -]?later'],
        'Kredivo' => ['paylater', '#f37d31', '#2b1200', 'KV', 'kredivo'],
        'Akulaku PayLater' => ['paylater', '#eb3223', '#ffffff', 'AK', 'akulaku(?: pay[ -]?later)?'],
        'Traveloka PayLater' => ['paylater', '#0194f3', '#10182b', 'TV', 'traveloka(?: pay[ -]?later)?'],
        'TikTok PayLater' => ['paylater', '#111111', '#25f4ee', 'TT', 'tiktok(?: shop)?(?: pay[ -]?later)?'],
        'Indodana PayLater' => ['paylater', '#ffba00', '#000000', 'ID', 'indodana(?: pay[ -]?later)?'],
        'Blibli Tiket PayLater' => ['paylater', '#0072ff', '#ffffff', 'BL', 'blibli(?: tiket)?(?: pay[ -]?later)?'],
        'Home Credit' => ['paylater', '#da1a32', '#ffffff', 'HC', 'home credit'],
        'Atome' => ['paylater', '#f0ff5f', '#141414', 'AT', 'atome'],
        'OVO PayLater' => ['paylater', '#5827d4', '#ffffff', 'OVL', 'ovo pay[ -]?later'],
        'Paylater BCA' => ['paylater', '#0061bc', '#ffffff', 'BCA', 'pay[ -]?later bca|bca pay[ -]?later'],
        'Livin\' Paylater Mandiri' => ['paylater', '#fdb515', '#003d79', 'MDR', 'livin\'? pay[ -]?later(?: mandiri)?|mandiri pay[ -]?later|pay[ -]?later mandiri'],
        'BRI Ceria' => ['paylater', '#00529c', '#ffffff', 'CR', 'bri ceria|ceria'],
        'BNI Paylater' => ['paylater', '#f15a23', '#ffffff', 'BNI', 'bni pay[ -]?later|pay[ -]?later bni|wondr pay[ -]?later'],
        'Allo PayLater' => ['paylater', '#ffbc25', '#282828', 'AL', 'allo pay[ -]?later'],
        'Jenius Paylater' => ['paylater', '#00a4de', '#00202c', 'JN', 'jenius pay[ -]?later'],
        'OCTO PayLater' => ['paylater', '#ed3024', '#ffffff', 'CB', 'octo pay[ -]?later|cimb(?: niaga)? pay[ -]?later'],
    ];

    /** Jenis penyedia untuk tiap jenis rekening. Tunai tidak punya penyedia. */
    public const KINDS = [
        'bank' => ['bank' => 'Bank'],
        'savings' => ['bank' => 'Bank'],
        'ewallet' => ['ewallet' => 'E-wallet'],
        'credit' => ['cc' => 'Kartu kredit', 'paylater' => 'Paylater'],
    ];

    /** Rekening tanpa penyedia yang dikenali memakai warna jenisnya. */
    public const TYPE = ['cash' => '#15803d', 'bank' => '#2563eb', 'savings' => '#0f766e', 'ewallet' => '#7c3aed', 'credit' => '#be185d'];

    /** @return object{color:string, ink:string, mark:?string} */
    public static function of(Account $account): object
    {
        $found = null;
        foreach ($account->type === 'cash' ? [] : [$account->institution, $account->name] as $i => $text) {
            // "Dana" juga kata biasa, misalnya "Dana darurat", jadi di nama rekening hanya berlaku untuk e-wallet.
            $found ??= $text ? self::match($text, $i === 1 && $account->type !== 'ewallet') : null;
        }
        [, $color, $ink, $mark] = $found ?? [null, self::TYPE[$account->type] ?? self::TYPE['bank'], '#ffffff', null];

        return (object) compact('color', 'ink', 'mark');
    }

    /** Kecocokan terpanjang yang menang, jadi "BCA Syariah" tidak terbaca sebagai "BCA". */
    private static function match(string $text, bool $skipDana): ?array
    {
        $best = null;
        $length = 0;
        foreach (self::LIST as $name => $brand) {
            if (strcasecmp($name, trim($text)) === 0 && ! ($skipDana && $name === 'DANA')) {
                return $brand;
            }
            if (($skipDana && $name === 'DANA') || ! preg_match_all("~\\b(?:{$brand[4]})\\b~i", $text, $m)) {
                continue;
            }
            if (($n = max(array_map('strlen', $m[0]))) > $length) {
                [$best, $length] = [$brand, $n];
            }
        }

        return $best;
    }
}
