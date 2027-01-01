<?php

/* Penjelasan AI pada Analisa Keuangan. Mati secara bawaan. Kunci API dan pemakaiannya milik pengelola server. */
return [
    'enabled' => (bool) env('ANALYSIS_AI', false),
    'key' => env('ANTHROPIC_API_KEY'),
    'model' => env('ANALYSIS_AI_MODEL', 'claude-opus-5-6'),
    // low, medium, high, xhigh, atau max. Makin tinggi makin lama dan mahal.
    'effort' => env('ANALYSIS_AI_EFFORT', 'medium'),
    // Batas tunggu dalam detik.
    'timeout' => (int) env('ANALYSIS_AI_TIMEOUT', 60),
];
