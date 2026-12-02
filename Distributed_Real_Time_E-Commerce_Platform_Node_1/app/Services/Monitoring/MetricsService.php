<?php

namespace App\Services\Monitoring;

use Monolog\LogRecord;
use Monolog\Processor\ProcessorInterface;
use RuntimeException;

final class MetricsService implements ProcessorInterface
{
    private const HTTP_BUCKETS = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10];
    private const EMAIL_OUTCOMES = ['processed', 'failed', 'invalid'];

    public function recordHttp(string $method, int $status, float $duration): void
    {
        $method = strtoupper($method);
        if (! in_array($method, ['GET', 'HEAD', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS'], true)) {
            $method = 'OTHER';
        }
        $status = max(100, min(599, $status));

        $this->mutate(function (array &$metrics) use ($method, $status, $duration): void {
            $key = $method.' '.$status;
            $metrics['http']['requests'][$key] = ($metrics['http']['requests'][$key] ?? 0) + 1;
            $histogram = &$metrics['http']['duration'][$key];
            $histogram ??= ['count' => 0, 'sum' => 0.0, 'buckets' => []];
            $histogram['count']++;
            $histogram['sum'] += $duration;
            foreach (self::HTTP_BUCKETS as $bucket) {
                $label = (string) $bucket;
                $histogram['buckets'][$label] = ($histogram['buckets'][$label] ?? 0)
                    + ($duration <= $bucket ? 1 : 0);
            }
            unset($histogram);
        }, 'http');
    }

    public function recordEmailWorker(string $outcome): void
    {
        if (! in_array($outcome, self::EMAIL_OUTCOMES, true)) {
            throw new \InvalidArgumentException('Unsupported email worker outcome.');
        }

        $this->mutate(function (array &$metrics) use ($outcome): void {
            $metrics['email_worker'][$outcome] = ($metrics['email_worker'][$outcome] ?? 0) + 1;
        }, 'worker');
    }

    public static function prometheus(): string
    {
        $service = new self();
        $metrics = $service->read('http');            // this instance only
        $workerMetrics = $service->read('worker');    // all email workers together
        $output = [
            '# HELP ecommerce_http_requests_total Total HTTP requests handled by Laravel.',
            '# TYPE ecommerce_http_requests_total counter',
        ];

        foreach ($metrics['http']['requests'] ?? [] as $key => $count) {
            [$method, $status] = explode(' ', $key, 2);
            $output[] = sprintf(
                'ecommerce_http_requests_total{method="%s",status="%s"} %d',
                $method,
                $status,
                $count,
            );
        }

        $output[] = '# HELP ecommerce_http_request_duration_seconds HTTP request duration in seconds.';
        $output[] = '# TYPE ecommerce_http_request_duration_seconds histogram';
        foreach ($metrics['http']['duration'] ?? [] as $key => $histogram) {
            [$method, $status] = explode(' ', $key, 2);
            foreach (self::HTTP_BUCKETS as $bucket) {
                $label = (string) $bucket;
                $output[] = sprintf(
                    'ecommerce_http_request_duration_seconds_bucket{method="%s",status="%s",le="%s"} %d',
                    $method,
                    $status,
                    $label,
                    $histogram['buckets'][$label] ?? 0,
                );
            }
            $output[] = sprintf(
                'ecommerce_http_request_duration_seconds_bucket{method="%s",status="%s",le="+Inf"} %d',
                $method,
                $status,
                $histogram['count'],
            );
            $output[] = sprintf(
                'ecommerce_http_request_duration_seconds_sum{method="%s",status="%s"} %s',
                $method,
                $status,
                self::number((float) $histogram['sum']),
            );
            $output[] = sprintf(
                'ecommerce_http_request_duration_seconds_count{method="%s",status="%s"} %d',
                $method,
                $status,
                $histogram['count'],
            );
        }

        $output[] = '# HELP ecommerce_email_worker_messages_total Email messages handled by the worker.';
        $output[] = '# TYPE ecommerce_email_worker_messages_total counter';
        foreach (self::EMAIL_OUTCOMES as $outcome) {
            $output[] = sprintf(
                'ecommerce_email_worker_messages_total{outcome="%s"} %d',
                $outcome,
                $workerMetrics['email_worker'][$outcome] ?? 0,
            );
        }

        return implode("\n", $output)."\n";
    }

    public function __invoke(LogRecord $record): LogRecord
    {
        $context = self::redact($record->context);
        $extra = array_merge($record->extra, [
            'timestamp' => $record->datetime->format(DATE_ATOM),
            'service' => (string) config('app.name', 'ecommerce-api'),
            'correlation_id' => $context['correlation_id'] ?? null,
        ]);

        return $record->with(
            message: self::redactString($record->message),
            context: $context,
            extra: $extra,
        );
    }

    private function mutate(callable $change, string $scope): void
    {
        $path = $this->path($scope);
        $directory = dirname($path);
        if (! is_dir($directory) && ! mkdir($directory, 0775, true) && ! is_dir($directory)) {
            throw new RuntimeException('Unable to create the metrics storage directory.');
        }

        $handle = fopen($path, 'c+');
        if ($handle === false) {
            throw new RuntimeException('Unable to open the metrics storage file.');
        }

        try {
            if (! flock($handle, LOCK_EX)) {
                throw new RuntimeException('Unable to lock the metrics storage file.');
            }
            rewind($handle);
            $contents = stream_get_contents($handle);
            $metrics = $contents === '' ? [] : json_decode($contents, true, 512, JSON_THROW_ON_ERROR);
            $change($metrics);
            $encoded = json_encode($metrics, JSON_THROW_ON_ERROR);
            rewind($handle);
            if (! ftruncate($handle, 0) || fwrite($handle, $encoded) === false || ! fflush($handle)) {
                throw new RuntimeException('Unable to persist metrics.');
            }
            flock($handle, LOCK_UN);
        } finally {
            fclose($handle);
        }
    }

    private function read(string $scope): array
    {
        $path = $this->path($scope);
        if (! is_file($path)) {
            return [];
        }

        $handle = fopen($path, 'rb');
        if ($handle === false) {
            throw new RuntimeException('Unable to read metrics storage.');
        }

        try {
            if (! flock($handle, LOCK_SH)) {
                throw new RuntimeException('Unable to lock metrics storage.');
            }
            $contents = stream_get_contents($handle);

            return $contents === '' ? [] : json_decode($contents, true, 512, JSON_THROW_ON_ERROR);
        } finally {
            flock($handle, LOCK_UN);
            fclose($handle);
        }
    }

    /**
     * Each API instance keeps its OWN file (named after the container), so /metrics shows
     * only what that instance served. The email workers share one file of their own.
     */
    private function path(string $scope): string
    {
        $host = preg_replace('/[^A-Za-z0-9_.-]/', '', (string) gethostname()) ?: 'local';
        $file = $scope === 'worker' ? 'metrics-worker.json' : 'metrics-'.$host.'.json';

        return storage_path('app/monitoring/'.$file);
    }

    private static function number(float $value): string
    {
        return rtrim(rtrim(sprintf('%.9F', $value), '0'), '.');
    }

    private static function redact(array $values): array
    {
        $safe = [];
        foreach ($values as $key => $value) {
            if (preg_match('/password|passwd|token|secret|api[_-]?key|credential|authorization/i', (string) $key)) {
                $safe[$key] = '[REDACTED]';
            } elseif (is_array($value)) {
                $safe[$key] = self::redact($value);
            } elseif ($value instanceof \Throwable) {
                $safe[$key] = ['class' => get_class($value)];
            } elseif (is_string($value)) {
                $safe[$key] = self::redactString($value);
            } elseif (is_object($value)) {
                $safe[$key] = ['class' => get_class($value)];
            } else {
                $safe[$key] = $value;
            }
        }

        return $safe;
    }

    private static function redactString(string $value): string
    {
        return preg_replace(
            '/\b(password|passwd|token|secret|api[_-]?key|credentials?|authorization)\b(\s*[:=]\s*|\s+)(?:"[^"]*"|\'[^\']*\'|[^\s,;]+)/i',
            '$1$2[REDACTED]',
            $value,
        ) ?? $value;
    }
}
