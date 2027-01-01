<?php

namespace App\Support;

use Illuminate\Support\Carbon;

/** Tulisan satu sel laporan, sama untuk layar dan PDF. */
class Cell
{
    public static function text(mixed $v, string $type): string
    {
        if ($v === null || $v === '') {
            return '';
        }

        return match (true) {
            is_string($v) => $type === 'date' ? Carbon::parse($v)->translatedFormat('j M Y') : $v,
            $type === 'money' => round($v, 2) == 0 ? '-' : ($v < 0 ? '('.number_format(-$v, config('finance.decimals'), ',', '.').')' : number_format($v, config('finance.decimals'), ',', '.')),
            default => qty($v, 4),
        };
    }
}
