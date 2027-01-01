<?php

return [
    'symbol' => env('FINANCE_CURRENCY_SYMBOL', 'Rp'),
    'decimals' => (int) env('FINANCE_DECIMALS', 0),
    'allow_registration' => (bool) env('ALLOW_REGISTRATION', true),
    // Patokan ROE dan ROA pada analisa keuangan, persen per tahun.
    'inflation' => (float) env('FINANCE_INFLATION', 3.5),
    'schedule_time' => env('FINANCE_SCHEDULE_TIME', '00:10'),
    'admin' => [
        'name' => env('ADMIN_NAME', 'Admin'),
        'email' => env('ADMIN_EMAIL'),
        'password' => env('ADMIN_PASSWORD'),
    ],
    // Sumber harga pasar. Kosongkan alamatnya untuk mematikan satu sumber.
    'prices' => [
        'enabled' => (bool) env('PRICE_AUTO', true),
        'times' => env('PRICE_TIMES', '09:30,16:45'),
        'gold_url' => env('PRICE_GOLD_URL', 'https://logam-mulia-api.iamutaki.workers.dev/api/prices/galeri24'),
        'digital_gold_url' => env('PRICE_DIGITAL_GOLD_URL', 'https://logam-mulia-api.iamutaki.workers.dev/api/prices/pegadaian'),
        'stock_url' => env('PRICE_STOCK_URL', 'https://query1.finance.yahoo.com/v8/finance/chart'),
        'crypto_url' => env('PRICE_CRYPTO_URL', 'https://api.coingecko.com/api/v3/simple/price'),
        'coingecko_key' => env('COINGECKO_API_KEY'),
    ],
    'force_https' => (bool) env('FORCE_HTTPS', false),
    // IP reverse proxy, dipisah koma. Pakai * hanya bila port aplikasi tidak terbuka ke publik.
    'trusted_proxies' => env('TRUSTED_PROXIES'),
];
