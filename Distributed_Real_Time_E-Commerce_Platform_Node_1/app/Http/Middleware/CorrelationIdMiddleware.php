<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Str;
use Symfony\Component\HttpFoundation\Response;

final class CorrelationIdMiddleware
{
    public function handle(Request $request, Closure $next): Response
    {
        $id = self::resolve($request->header('X-Correlation-ID'));
        $request->attributes->set('correlation_id', $id);
        Log::withContext(['correlation_id' => $id]);

        $response = $next($request);
        $response->headers->set('X-Correlation-ID', $id);

        return $response;
    }

    public static function current(): string
    {
        if (app()->bound('request')) {
            $id = app('request')->attributes->get('correlation_id');
            if (is_string($id) && $id !== '') {
                return $id;
            }
        }

        return (string) Str::uuid();
    }

    public static function resolve(?string $candidate): string
    {
        if (is_string($candidate) && preg_match(
            '/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i',
            $candidate
        )) {
            return strtolower($candidate);
        }

        return (string) Str::uuid();
    }

    /** @return array<string, array<int, string>> */
    public static function grpcMetadata(): array
    {
        return ['x-correlation-id' => [self::current()]];
    }
}
