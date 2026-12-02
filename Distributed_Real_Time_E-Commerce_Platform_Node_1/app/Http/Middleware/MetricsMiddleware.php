<?php

namespace App\Http\Middleware;

use App\Services\Monitoring\MetricsService;
use Closure;
use Illuminate\Auth\AuthenticationException;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Log;
use Illuminate\Validation\ValidationException;
use Symfony\Component\HttpFoundation\Response;
use Symfony\Component\HttpKernel\Exception\HttpExceptionInterface;
use Throwable;

final class MetricsMiddleware
{
    public function handle(Request $request, Closure $next): Response
    {
        if ($request->is('metrics')) {
            return response(MetricsService::prometheus(), 200, [
                'Content-Type' => 'text/plain; version=0.0.4; charset=utf-8',
                'X-Correlation-ID' => CorrelationIdMiddleware::current(),
            ]);
        }

        $startedAt = hrtime(true);
        $status = 500;

        try {
            $response = $next($request);
            $status = $response->getStatusCode();
            $response->headers->set('X-Correlation-ID', CorrelationIdMiddleware::current());

            return $response;
        } catch (Throwable $exception) {
            if ($exception instanceof ValidationException) {
                $status = $exception->status;
            } elseif ($exception instanceof AuthenticationException) {
                $status = 401;
            } elseif ($exception instanceof HttpExceptionInterface) {
                $status = $exception->getStatusCode();
            } elseif ($exception instanceof \Illuminate\Database\Eloquent\ModelNotFoundException) {
                $status = 404;
            } elseif ($exception instanceof \Illuminate\Auth\Access\AuthorizationException) {
                $status = 403;
            }

            throw $exception;
        } finally {
            $seconds = (hrtime(true) - $startedAt) / 1_000_000_000;
            (new MetricsService())->recordHttp($request->method(), $status, $seconds);

            // One log line per request: lets us follow a Correlation ID through the API (and see which instance served it).
            Log::info('HTTP request completed.', [
                'method' => $request->method(),
                'path' => $request->path(),
                'status' => $status,
                'duration_ms' => (int) round($seconds * 1000),
                'instance' => gethostname(),
            ]);
        }
    }
}
