<?php

namespace App\Actions;

use Laravel\Fortify\Contracts\FailedPasswordResetLinkRequestResponse;
use Laravel\Fortify\Contracts\SuccessfulPasswordResetLinkRequestResponse;

/** Jawaban yang sama untuk email terdaftar maupun tidak, supaya daftar pengguna tidak bisa ditebak. */
class ResetLinkSent implements FailedPasswordResetLinkRequestResponse, SuccessfulPasswordResetLinkRequestResponse
{
    public function toResponse($request)
    {
        return back()->with('status', 'Bila email itu terdaftar, tautannya sudah dikirim. Periksa juga folder spam.');
    }
}
