<?php

namespace Tests\Feature;

use App\Modules\Notifications\Application\Contracts\NotificationMailGatewayInterface;
use App\Modules\Notifications\Application\UseCases\DeliverEmailNotificationUseCase;
use App\Shared\Contracts\CacheStore;
use Mockery;
use RuntimeException;
use Tests\TestCase;

class DeliverEmailNotificationTest extends TestCase
{
    public function test_duplicate_messages_do_not_send_again(): void
    {
        $mail = Mockery::mock(NotificationMailGatewayInterface::class);
        $mail->shouldReceive('send')->once();
        $cache = Mockery::mock(CacheStore::class);
        $cache->shouldReceive('has')->twice()->with('notification:email:4821:sent')->andReturn(false, true);
        $cache->shouldReceive('add')->once()->with('notification:email:4821:lock', 60)->andReturn(true);
        $cache->shouldReceive('put')->once()->with('notification:email:4821:sent', 1, 604800);
        $cache->shouldReceive('forget')->once()->with('notification:email:4821:lock');
        $deliver = new DeliverEmailNotificationUseCase($mail, $cache);
        $payload = $this->emailPayload(4821);

        $deliver->execute($payload);
        $deliver->execute($payload);
    }

    public function test_failed_email_releases_its_lock_for_a_retry(): void
    {
        $mail = Mockery::mock(NotificationMailGatewayInterface::class);
        $mail->shouldReceive('send')->once()->andThrow(new RuntimeException('SMTP unavailable'));
        $cache = Mockery::mock(CacheStore::class);
        $cache->shouldReceive('has')->once()->with('notification:email:4822:sent')->andReturn(false);
        $cache->shouldReceive('add')->once()->with('notification:email:4822:lock', 60)->andReturn(true);
        $cache->shouldReceive('forget')->once()->with('notification:email:4822:lock');
        $deliver = new DeliverEmailNotificationUseCase($mail, $cache);

        try {
            $deliver->execute($this->emailPayload(4822));
            $this->fail('The failed email should be retried by RabbitMQ.');
        } catch (RuntimeException $exception) {
            $this->assertSame('SMTP unavailable', $exception->getMessage());
        }
    }

    public function test_busy_lock_causes_the_message_to_be_retried(): void
    {
        $mail = Mockery::mock(NotificationMailGatewayInterface::class);
        $mail->shouldNotReceive('send');
        $cache = Mockery::mock(CacheStore::class);
        $cache->shouldReceive('has')->once()->with('notification:email:4823:sent')->andReturn(false);
        $cache->shouldReceive('add')->once()->with('notification:email:4823:lock', 60)->andReturn(false);
        $deliver = new DeliverEmailNotificationUseCase($mail, $cache);

        $this->expectException(RuntimeException::class);
        $deliver->execute($this->emailPayload(4823));
    }

    /**
     * @return array<string, mixed>
     */
    private function emailPayload(int $notificationId): array
    {
        return [
            'notification_id' => $notificationId,
            'to_email' => 'customer@example.test',
            'to_name' => 'Customer',
            'type' => 'order.placed',
            'title' => 'Order received',
            'body' => 'Your order was received.',
        ];
    }
}
