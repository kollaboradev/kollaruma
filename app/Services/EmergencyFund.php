<?php

namespace App\Services;

class EmergencyFund
{
    /** Patokan umum: 3-12 bulan pengeluaran pokok, makin besar bila penghasilan tak tetap atau tanggungan banyak. */
    public static function months(string $stability, int $dependants): int
    {
        $base = ['stable' => 3, 'moderate' => 6, 'unstable' => 9][$stability];

        return min(12, $base + ($dependants === 0 ? 0 : ($dependants <= 2 ? 2 : 3)));
    }
}
