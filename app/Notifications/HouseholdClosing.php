<?php

namespace App\Notifications;

use Illuminate\Notifications\Messages\MailMessage;
use Illuminate\Notifications\Notification;
use Illuminate\Support\Carbon;

class HouseholdClosing extends Notification
{
    public function __construct(private string $household, private Carbon $at) {}

    public function via(object $notifiable): array
    {
        return ['mail'];
    }

    public function toMail(object $notifiable): MailMessage
    {
        return (new MailMessage)->subject("{$this->household} akan dihapus")->greeting('Halo,')
            ->line("Pemilik meminta penghapusan {$this->household} beserta seluruh catatannya pada {$this->at->translatedFormat('j F Y')}.")
            ->line('Sebelum tanggal itu Anda masih bisa masuk dan mengekspor data. Pemilik juga masih bisa membatalkannya.')
            ->action('Ekspor data', route('profile.export'))->salutation(config('app.name'));
    }
}
