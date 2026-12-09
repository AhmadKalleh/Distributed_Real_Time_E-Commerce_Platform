<?php

namespace App\Modules\Notifications\Application\UseCases;

use App\Modules\Notifications\Application\Contracts\NotificationMailGatewayInterface;
use App\Modules\Notifications\Application\DTOs\Notifications\EmailMessageDTO;
use App\Shared\Contracts\CacheStore;
use Illuminate\Support\Facades\Log;
use RuntimeException;
use Throwable;

/** Worker side: turns a RabbitMQ message into a real email. Throws on failure so it is retried. */
final readonly class DeliverEmailNotificationUseCase
{
    /** RabbitMQ topic shared by the publisher (EmailNotificationChannel) and the worker. */
    public const TOPIC = 'notification.email';

    private const LOCK_TTL = 90;

    private const SENT_TTL = 604800;

    public function __construct(
        private NotificationMailGatewayInterface $mail,
        private CacheStore $cache,
    ) {}

    /** @param array<string, mixed> $payload */
    public function execute(array $payload): void
    {
        $email = EmailMessageDTO::fromArray($payload);
        $sentKey = "notification:email:{$email->notificationId}:sent";
        $lockKey = "notification:email:{$email->notificationId}:lock";

        if ($this->cache->has($sentKey)) {
            Log::info('Email notification was already sent.', [
                'notification_id' => $email->notificationId,
            ]);

            return;
        }

        if (! $this->cache->add($lockKey, self::LOCK_TTL)) {
            throw new RuntimeException("Email notification {$email->notificationId} is already being sent.");
        }

        try {
            $this->mail->send($email);
        } catch (Throwable $exception) {
            $this->cache->forget($lockKey);

            throw $exception;
        }

        $this->cache->put($sentKey, 1, self::SENT_TTL);
        $this->cache->forget($lockKey);

        Log::info('Email notification sent.', [
            'notification_id' => $email->notificationId,
            'to' => $email->toEmail,
        ]);

        // $email = EmailMessageDTO::fromArray($payload);
        // $this->mail->send($email);
    }
}
