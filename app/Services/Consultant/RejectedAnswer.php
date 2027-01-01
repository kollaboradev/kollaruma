<?php

namespace App\Services\Consultant;

use RuntimeException;

/** Jawaban AI yang tidak lolos pemeriksaan. Pesannya tidak pernah memuat isi jawaban. */
class RejectedAnswer extends RuntimeException {}
