<?php

declare(strict_types=1);

namespace Formwright\Idempotency;

use Closure;
use Formwright\Idempotency\Store\IdempotencyStore;
use Psr\Log\LoggerInterface;

/**
 * The protocol in one class, with no framework. An adapter calls `begin` before the handler,
 * then `finish` or `abort`. The PSR-15 middleware, the Laravel middleware and the Symfony
 * subscriber are such adapters.
 */
final class IdempotencyEngine
{
    /** The warning text of the two events that need an action. */
    private const WARNINGS = [
        'too-large' => 'the body is over maxBodyBytes, so the request has no protection.',
        'anonymous-scope' => 'a required route has the anonymous scope, so all anonymous clients share its keys. Set the scope option.',
    ];

    private readonly IdempotencyStore $store;

    /** @var Closure(IdempotencyEvent): void */
    private readonly Closure $onEvent;

    private bool $anonymousReported = false;

    public function __construct(private readonly EngineOptions $options)
    {
        $this->store = $options->store;
        $this->onEvent = $options->onEvent ?? self::defaultOnEvent($options->logger);
    }

    public function options(): EngineOptions
    {
        return $this->options;
    }

    /**
     * Decides what happens to a request before the handler (steps 1 to 6 of the protocol).
     */
    public function begin(EngineRequest $request): Begin
    {
        $started = hrtime(true);
        $method = strtoupper($request->method);
        $path = $request->path;
        $emit = fn (string $type, ?string $key = null) => ($this->onEvent)(
            new IdempotencyEvent($type, $method, $path, $key, self::since($started)),
        );
        $problem = function (string $name, ?string $key = null) use ($emit): Begin {
            $emit($name, $key);

            return Begin::respond(Problems::problemResponse($name));
        };

        if (! in_array($method, $this->options->methods, true)) {
            return Begin::pass();
        }
        $required = $request->required ?? $this->options->isRequired($path, $method);
        $parsed = Key::parseKey($request->key);
        if ($parsed->result === 'missing') {
            return $required ? $problem('missing-key') : Begin::pass();
        }
        if ($parsed->result === 'invalid') {
            return $problem('invalid-key');
        }

        if (($request->contentLength ?? 0) > $this->options->maxBodyBytes) {
            $emit('too-large');

            return Begin::pass();
        }
        $body = ($request->body)();
        $size = $body instanceof ParsedForm ? $body->size() : strlen($body);
        if ($size > $this->options->maxBodyBytes) {
            $emit('too-large');

            return Begin::pass();
        }

        $scope = ($request->scope)();
        $key = Scope::storeKey($scope, $method, $path, (string) $parsed->key);
        if ($scope === Scope::ANONYMOUS && ! $this->anonymousReported && $required) {
            $this->anonymousReported = true;
            $emit('anonymous-scope', $key);
        }
        $print = $body instanceof ParsedForm
            ? Fingerprint::fromPartDigests($method, $request->target, $body->digests())
            : Fingerprint::fingerprint($method, $request->target, $request->contentType, $body);
        $claim = $this->store->claim($key, $print, $this->options->ttl);
        if ($claim->outcome === 'claimed') {
            $emit('claimed', $key);

            return Begin::proceed(new Ticket($key, (string) $claim->token, $method, $path, $started));
        }
        if ($claim->fingerprint !== $print) {
            return $problem('key-reused', $key);
        }
        if ($claim->outcome === 'in-flight') {
            return $problem('in-progress', $key);
        }
        $emit('replayed', $key);

        return Begin::respond($this->replay($claim->response));
    }

    /**
     * Saves or releases the record after the handler, by the status of its response (step 7).
     *
     * @param  Ticket  $ticket  The ticket from `begin`.
     * @param  SavedResponse  $response  The status, the headers and the full body of the handler
     *                                   response.
     */
    public function finish(Ticket $ticket, SavedResponse $response): void
    {
        if (ResponseRules::saveDecision($response->status, $this->options->saveServerErrors) === 'release') {
            $this->abort($ticket);

            return;
        }
        $body = ResponseRules::fitsResponseLimit(strlen($response->body), $this->options->maxResponseBytes)
            ? $response->body
            : '';
        $this->store->complete(
            $ticket->storeKey,
            $ticket->token,
            new SavedResponse(
                $response->status,
                ResponseRules::savedHeaders($response->headers, $this->options->saveHeaders),
                $body,
            ),
            $this->options->ttl,
        );
        $this->emitFor('saved', $ticket);
    }

    /**
     * Releases the record after an exception in the handler, so that a retry runs it again.
     */
    public function abort(Ticket $ticket): void
    {
        $this->store->release($ticket->storeKey, $ticket->token);
        $this->emitFor('released', $ticket);
    }

    /**
     * A saved response with the replay header.
     */
    public function replay(SavedResponse $saved): SavedResponse
    {
        return new SavedResponse(
            $saved->status,
            [...$saved->headers, [strtolower(ResponseRules::REPLAYED_HEADER[0]), ResponseRules::REPLAYED_HEADER[1]]],
            $saved->body,
        );
    }

    private function emitFor(string $type, Ticket $ticket): void
    {
        ($this->onEvent)(new IdempotencyEvent(
            $type,
            $ticket->method,
            $ticket->path,
            $ticket->storeKey,
            self::since($ticket->started),
        ));
    }

    private static function since(int $started): float
    {
        return (hrtime(true) - $started) / 1e6;
    }

    /**
     * The default onEvent: a debug line to the logger for each event, and a warning for
     * `too-large` and `anonymous-scope`. With no logger, only the two warnings, to the PHP error
     * log (DEC-4 of the protocol).
     *
     * @return Closure(IdempotencyEvent): void
     */
    public static function defaultOnEvent(?LoggerInterface $logger): Closure
    {
        return function (IdempotencyEvent $event) use ($logger): void {
            $warning = self::WARNINGS[$event->type] ?? null;
            if ($warning !== null) {
                $line = "[idempotency] {$event->method} {$event->path}: {$warning}";
                $logger === null ? error_log($line) : $logger->warning($line, $event->toArray());

                return;
            }
            $logger?->debug("[idempotency] {$event->type} {$event->method} {$event->path}", $event->toArray());
        };
    }
}
