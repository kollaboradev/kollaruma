<?php

namespace App\Notifications;

use Illuminate\Auth\Notifications\VerifyEmail as Base;
use Illuminate\Notifications\Messages\MailMessage;

class VerifyEmail extends Base
{
    protected function buildMailMessage($url): MailMessage
    {
        return (new MailMessage)->subject('Verifikasi email '.config('app.name'))->greeting('Halo,')
            ->line('Tekan tombol di bawah untuk memastikan email ini milik Anda.')->action('Verifikasi email', $url)
            ->line('Tautan ini berlaku 60 menit. Abaikan email ini bila Anda tidak mendaftar.')->salutation(config('app.name'));
    }
}
