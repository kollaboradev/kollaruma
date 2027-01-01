<?php

namespace App\Notifications;

use App\Models\Invitation;
use Illuminate\Notifications\Messages\MailMessage;
use Illuminate\Notifications\Notification;

class Invited extends Notification
{
    public function __construct(private string $household, private string $inviter, private string $role, #[\SensitiveParameter] private string $url) {}

    public function via(object $notifiable): array
    {
        return ['mail'];
    }

    public function toMail(object $notifiable): MailMessage
    {
        return (new MailMessage)->subject("Undangan bergabung ke {$this->household}")->greeting('Halo,')
            ->line("{$this->inviter} mengundang Anda bergabung ke {$this->household} di ".config('app.name')." sebagai {$this->role}.")
            ->action('Buka undangan', $this->url)
            ->line('Undangan berlaku '.Invitation::DAYS.' hari, hanya bisa dipakai sekali, dan hanya dengan alamat email ini.')
            ->line('Abaikan email ini bila Anda tidak mengenal pengirimnya.')->salutation(config('app.name'));
    }
}
