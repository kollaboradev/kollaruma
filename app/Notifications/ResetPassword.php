<?php

namespace App\Notifications;

use Illuminate\Auth\Notifications\ResetPassword as Base;
use Illuminate\Notifications\Messages\MailMessage;

class ResetPassword extends Base
{
    protected function buildMailMessage($url): MailMessage
    {
        return (new MailMessage)->subject('Atur ulang kata sandi '.config('app.name'))->greeting('Halo,')
            ->line('Kami menerima permintaan untuk mengatur ulang kata sandi akun ini.')->action('Buat kata sandi baru', $url)
            ->line('Tautan ini berlaku '.config('auth.passwords.users.expire').' menit. Abaikan email ini bila Anda tidak memintanya.')->salutation(config('app.name'));
    }
}
