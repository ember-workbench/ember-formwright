<?php

declare(strict_types=1);

namespace Formwright\Idempotency\Store;

use Closure;
use Formwright\Idempotency\SavedResponse;

/**
 * A store in the memory of one PHP process. Use it for tests only: PHP-FPM and `php -S` share
 * no memory between requests, so each request gets an empty store. A long-running server
 * (Octane, RoadRunner, Swoole) with one worker can use it too.
 */
final class MemoryStore implements IdempotencyStore
{
    private const SWEEP_EVERY = 1_000;

    /** @var array<string, array{state: string, fingerprint: string, token: string, response: ?SavedResponse, expires: int}> */
    private array $records = [];

    private readonly Closure $now;

    private int $lastSweep;

    /**
     * @param  (Closure(): int)|null  $now  The clock, in milliseconds. Tests pass a fake one. The
     *                                      default is Unix time.
     */
    public function __construct(?Closure $now = null)
    {
        $this->now = $now ?? time(...);
        $this->lastSweep = ($this->now)();
    }

    /** The number of records, including the expired ones that a sweep did not drop yet. */
    public function size(): int
    {
        return count($this->records);
    }

    public function claim(string $storeKey, string $fingerprint, int $lockTimeout): Claim
    {
        $now = ($this->now)();
        $this->sweep($now);
        $entry = $this->records[$storeKey] ?? null;
        if ($entry !== null && $entry['expires'] >= $now) {
            return $entry['response'] === null
                ? Claim::inFlight($entry['fingerprint'])
                : Claim::completed($entry['fingerprint'], $entry['response']);
        }
        $token = Clock::token();
        $this->records[$storeKey] = [
            'state' => 'in-flight',
            'fingerprint' => $fingerprint,
            'token' => $token,
            'response' => null,
            'expires' => $now + $lockTimeout,
        ];

        return Claim::claimed($token);
    }

    public function complete(string $storeKey, string $token, SavedResponse $response, int $ttl): void
    {
        $entry = $this->records[$storeKey] ?? null;
        if ($entry !== null && $entry['state'] === 'in-flight' && $entry['token'] === $token) {
            $this->records[$storeKey] = [
                ...$entry,
                'state' => 'completed',
                'response' => $response,
                'expires' => ($this->now)() + $ttl,
            ];
        }
    }

    public function release(string $storeKey, string $token): void
    {
        $entry = $this->records[$storeKey] ?? null;
        if ($entry !== null && $entry['state'] === 'in-flight' && $entry['token'] === $token) {
            unset($this->records[$storeKey]);
        }
    }

    private function sweep(int $now): void
    {
        if ($now - $this->lastSweep < self::SWEEP_EVERY) {
            return;
        }
        $this->lastSweep = $now;
        foreach ($this->records as $key => $entry) {
            if ($entry['expires'] < $now) {
                unset($this->records[$key]);
            }
        }
    }
}
