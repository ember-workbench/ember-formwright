<?php

declare(strict_types=1);

// The PSR-15 middleware, against the requirements FR-6 to FR-13 and NFR-2 of the plan. The same
// cases as the tests of the Fetch API middleware in TypeScript.

use Formwright\Idempotency\EngineOptions;
use Formwright\Idempotency\IdempotencyEvent;
use Formwright\Idempotency\Psr15\IdempotencyMiddleware;
use Formwright\Idempotency\Scope;
use Formwright\Idempotency\Store\IdempotencyStore;
use Formwright\Idempotency\Store\MemoryStore;
use Nyholm\Psr7\Factory\Psr17Factory;
use Nyholm\Psr7\ServerRequest;
use Nyholm\Psr7\UploadedFile;
use Psr\Http\Message\ResponseInterface;
use Psr\Http\Message\ServerRequestInterface;
use Psr\Http\Server\RequestHandlerInterface;

const KEY = '8e03978e-40d5-43e8-bc93-6894a57f9324';
const DOCS = 'https://ember-workbench.dev/formwright/guide/going-further/idempotency.md';

/**
 * A handler that counts its calls and answers as the setup asks.
 */
final class CountingHandler implements RequestHandlerInterface
{
    public int $count = 0;

    /** @var list<string> */
    public array $bodies = [];

    /**
     * @param  array{status?: int|Closure(): int, headers?: array<string, string|list<string>>, body?: string, throws?: bool, during?: Closure(ServerRequestInterface): void}  $setup
     */
    public function __construct(private readonly array $setup = [])
    {
    }

    public function handle(ServerRequestInterface $request): ResponseInterface
    {
        $this->count++;
        $text = (string) $request->getBody();
        $this->bodies[] = $text;
        if (isset($this->setup['during'])) {
            ($this->setup['during'])($request);
        }
        if ($this->setup['throws'] ?? false) {
            throw new RuntimeException('boom');
        }
        $status = $this->setup['status'] ?? 201;
        $status = $status instanceof Closure ? $status() : $status;
        $response = (new Psr17Factory())->createResponse($status)->withHeader('Content-Type', 'application/json');
        foreach ($this->setup['headers'] ?? [] as $name => $value) {
            $response = $response->withHeader($name, $value);
        }
        $body = $this->setup['body'] ?? json_encode(['id' => 40 + $this->count, 'echo' => $text]);

        return $response->withBody((new Psr17Factory())->createStream($body));
    }
}

/**
 * @param  array<string, mixed>  $setup
 * @param  array<string, mixed>  $options
 * @return object{middleware: IdempotencyMiddleware, handler: CountingHandler, events: ArrayObject<int, IdempotencyEvent>, store: IdempotencyStore}
 */
function app(array $setup = [], array $options = []): object
{
    $events = new ArrayObject();
    $store = $options['store'] ?? new MemoryStore();
    $scope = $options['scope'] ?? null;
    unset($options['store'], $options['scope']);
    $factory = new Psr17Factory();
    $middleware = new IdempotencyMiddleware(
        new EngineOptions(...[
            'store' => $store,
            'onEvent' => fn (IdempotencyEvent $e) => $events->append($e),
            ...$options,
        ]),
        $factory,
        $factory,
        $scope,
    );

    return (object) [
        'middleware' => $middleware,
        'handler' => new CountingHandler($setup),
        'events' => $events,
        'store' => $store,
    ];
}

/**
 * @param  array<string, string>|null  $headers  The headers; null for the default.
 */
function post(mixed $body = ['sku' => 'TBL-OAK-180', 'qty' => 1], ?array $headers = null, string $path = '/orders', string $method = 'POST'): ServerRequest
{
    $headers ??= ['Content-Type' => 'application/json', 'Idempotency-Key' => '"'.KEY.'"'];

    return new ServerRequest($method, "http://localhost{$path}", $headers, is_string($body) ? $body : json_encode($body));
}

function send(object $app, ServerRequestInterface $request): ResponseInterface
{
    return $app->middleware->process($request, $app->handler);
}

/**
 * @return array<string, mixed>
 */
function problemOf(ResponseInterface $response): array
{
    expect($response->getHeaderLine('Content-Type'))->toBe('application/problem+json');
    expect($response->getHeaderLine('Content-Language'))->toBe('en');

    return json_decode((string) $response->getBody(), true);
}

/**
 * @return list<string>
 */
function eventTypes(object $app): array
{
    return array_map(fn (IdempotencyEvent $e) => $e->type, $app->events->getArrayCopy());
}

test('FR-6: a new key runs the handler one time', function () {
    $a = app();
    $response = send($a, post());
    expect($response->getStatusCode())->toBe(201);
    expect($response->hasHeader('Idempotent-Replayed'))->toBeFalse();
    expect(json_decode((string) $response->getBody(), true)['id'])->toBe(41);
    expect($a->handler->count)->toBe(1);
    expect(eventTypes($a))->toBe(['claimed', 'saved']);
});

test('FR-7: a retry gets the saved response, and the handler does not run', function () {
    $a = app(['headers' => ['Location' => '/orders/41']]);
    $first = send($a, post());
    $retry = send($a, post());
    expect($retry->getStatusCode())->toBe(201);
    expect($retry->getHeaderLine('Location'))->toBe('/orders/41');
    expect($retry->getHeaderLine('Idempotent-Replayed'))->toBe('true');
    expect((string) $retry->getBody())->toBe((string) $first->getBody());
    expect($a->handler->count)->toBe(1);
    expect(eventTypes($a))->toBe(['claimed', 'saved', 'replayed']);
});

test('FR-8: a retry during the first request gets 409 with Retry-After', function () {
    $inner = null;
    $a = app(['during' => function () use (&$inner, &$a) {
        $inner = $a->middleware->process(post(), new CountingHandler());
    }]);
    expect(send($a, post())->getStatusCode())->toBe(201);
    expect($inner->getStatusCode())->toBe(409);
    expect($inner->getHeaderLine('Retry-After'))->toBe('1');
    expect(problemOf($inner)['type'])->toBe(DOCS.'#in-progress');
    expect($a->handler->count)->toBe(1);
});

test('FR-9: a key with a different payload gets 422, and the handler does not run', function () {
    $a = app();
    send($a, post(['qty' => 1]));
    $reused = send($a, post(['qty' => 2]));
    expect($reused->getStatusCode())->toBe(422);
    expect(problemOf($reused)['type'])->toBe(DOCS.'#key-reused');
    expect($a->handler->count)->toBe(1);
});

test('FR-9: a different payload during the first request also gets 422', function () {
    $inner = null;
    $a = app(['during' => function () use (&$inner, &$a) {
        $inner = $a->middleware->process(post(['qty' => 2]), new CountingHandler());
    }]);
    send($a, post(['qty' => 1]));
    expect($inner->getStatusCode())->toBe(422);
});

test('FR-10: a required route refuses a request with no key', function () {
    $a = app([], ['required' => ['/payments']]);
    $response = send($a, post([], [], '/payments'));
    expect($response->getStatusCode())->toBe(400);
    expect(problemOf($response)['type'])->toBe(DOCS.'#missing-key');
    expect($a->handler->count)->toBe(0);
});

test('FR-10: required: true covers each route', function () {
    $a = app([], ['required' => true]);
    expect(send($a, post([], []))->getStatusCode())->toBe(400);
});

test('FR-10: required can be a function of the path and the method', function () {
    $a = app([], ['required' => fn (string $path, string $method) => $path === '/payments' && $method === 'POST']);
    expect(send($a, post([], [], '/payments'))->getStatusCode())->toBe(400);
    expect(send($a, post([], [], '/orders'))->getStatusCode())->toBe(201);
});

test('FR-10: each route refuses a key out of the format', function () {
    $a = app();
    $response = send($a, post([], ['Idempotency-Key' => '"abc"']));
    expect($response->getStatusCode())->toBe(400);
    expect(problemOf($response)['type'])->toBe(DOCS.'#invalid-key');
    expect($a->handler->count)->toBe(0);
});

test('FR-10: two header lines are one invalid value', function () {
    $a = app();
    $request = post()->withHeader('Idempotency-Key', ['"aaaaaaaaaaaaaaaa"', '"bbbbbbbbbbbbbbbb"']);
    expect(send($a, $request)->getStatusCode())->toBe(400);
});

test('FR-10: a route that is not required runs with no key', function () {
    $a = app();
    expect(send($a, post([], []))->getStatusCode())->toBe(201);
    expect(send($a, post([], []))->getStatusCode())->toBe(201);
    expect($a->handler->count)->toBe(2);
});

test('a method out of the list runs with no protection', function () {
    $a = app();
    expect(send($a, post([], null, '/orders', 'PUT'))->getStatusCode())->toBe(201);
    send($a, post([], null, '/orders', 'PUT'));
    expect($a->handler->count)->toBe(2);
});

test('the methods option adds a method', function () {
    $a = app([], ['methods' => ['POST', 'put']]);
    send($a, post([], null, '/orders', 'PUT'));
    $replay = send($a, post([], null, '/orders', 'PUT'));
    expect($replay->getHeaderLine('Idempotent-Replayed'))->toBe('true');
    expect($a->handler->count)->toBe(1);
});

test('FR-11: a key is scoped to the principal', function () {
    $a = app([], ['scope' => fn (ServerRequestInterface $r) => $r->getHeaderLine('X-User') ?: null]);
    send($a, post([], ['Idempotency-Key' => KEY, 'X-User' => 'a']));
    $b = send($a, post([], ['Idempotency-Key' => KEY, 'X-User' => 'b']));
    expect($b->hasHeader('Idempotent-Replayed'))->toBeFalse();
    expect($a->handler->count)->toBe(2);
});

test('FR-11: with no scope hook, the Authorization header is the scope', function () {
    $a = app();
    $as = fn (string $token) => post([], ['Idempotency-Key' => KEY, 'Authorization' => "Bearer {$token}"]);
    send($a, $as('a'));
    send($a, $as('b'));
    expect($a->handler->count)->toBe(2);
    expect(send($a, $as('a'))->getHeaderLine('Idempotent-Replayed'))->toBe('true');
    expect($a->handler->count)->toBe(2);
});

test('FR-11: a key is scoped to the method and the path', function () {
    $a = app();
    send($a, post([]));
    send($a, post([], null, '/invoices'));
    send($a, post([], null, '/orders', 'PATCH'));
    expect($a->handler->count)->toBe(3);
});

test('FR-11: the store key hashes the scope, the method, the path and the key', function () {
    $a = app();
    send($a, post([], null, '/orders?draft=1'));
    expect($a->events[0]->storeKey)->toBe(Scope::storeKey('anonymous', 'POST', '/orders', KEY));
});

test('FR-12: a server error releases the key', function () {
    $statuses = [500, 201];
    $a = app(['status' => function () use (&$statuses) {
        return array_shift($statuses) ?? 201;
    }]);
    expect(send($a, post())->getStatusCode())->toBe(500);
    $retry = send($a, post());
    expect($retry->getStatusCode())->toBe(201);
    expect($retry->hasHeader('Idempotent-Replayed'))->toBeFalse();
    expect($a->handler->count)->toBe(2);
    expect(eventTypes($a))->toContain('released');
});

test('FR-12: a status releases the key', function (int $status) {
    $statuses = [$status, 201];
    $a = app(['status' => function () use (&$statuses) {
        return array_shift($statuses) ?? 201;
    }]);
    send($a, post());
    expect(send($a, post())->getStatusCode())->toBe(201);
    expect($a->handler->count)->toBe(2);
})->with([408, 425, 429]);

test('FR-12: an exception releases the key and goes on to the caller', function () {
    $a = app(['throws' => true]);
    expect(fn () => send($a, post()))->toThrow(RuntimeException::class, 'boom');
    expect(fn () => send($a, post()))->toThrow(RuntimeException::class, 'boom');
    expect($a->handler->count)->toBe(2);
});

test('FR-12: saveServerErrors saves a 500', function () {
    $statuses = [500, 201];
    $a = app(['status' => function () use (&$statuses) {
        return array_shift($statuses) ?? 201;
    }], ['saveServerErrors' => true]);
    send($a, post());
    $retry = send($a, post());
    expect($retry->getStatusCode())->toBe(500);
    expect($retry->getHeaderLine('Idempotent-Replayed'))->toBe('true');
    expect($a->handler->count)->toBe(1);
});

test('a 4xx of the handler is saved', function () {
    $a = app(['status' => 404]);
    send($a, post());
    $retry = send($a, post());
    expect($retry->getStatusCode())->toBe(404);
    expect($retry->getHeaderLine('Idempotent-Replayed'))->toBe('true');
    expect($a->handler->count)->toBe(1);
});

test('FR-13: a record expires after the ttl', function () {
    $now = 0;
    $a = app([], ['store' => new MemoryStore(function () use (&$now) {
        return $now;
    }), 'ttl' => 1_000]);
    send($a, post());
    $now = 1_001;
    expect(send($a, post())->hasHeader('Idempotent-Replayed'))->toBeFalse();
    expect($a->handler->count)->toBe(2);
});

test('FR-13: a lock expires after lockTimeout', function () {
    $now = 0;
    $during = [];
    $a = null;
    $a = app(['during' => function () use (&$a, &$now, &$during) {
        if ($a->handler->count > 1) {
            return;
        }
        // The first request is still in the handler, so its lock is in the store.
        foreach ([2_000, 2_001] as $time) {
            $now = $time;
            $during[] = send($a, post());
        }
    }], ['store' => new MemoryStore(function () use (&$now) {
        return $now;
    }), 'lockTimeout' => 2_000]);
    expect(send($a, post())->getStatusCode())->toBe(201);
    expect(array_map(fn (ResponseInterface $response) => $response->getStatusCode(), $during))->toBe([409, 201]);
    expect($during[1]->hasHeader('Idempotent-Replayed'))->toBeFalse();
    expect($a->handler->count)->toBe(2);
});

test('NFR-2: a replay has the allowed headers, and never Set-Cookie', function () {
    $a = app(['headers' => ['Location' => '/orders/41', 'Set-Cookie' => 'session=abc', 'X-Request-Id' => 'r1']]);
    send($a, post());
    $retry = send($a, post());
    expect($retry->getHeaderLine('Location'))->toBe('/orders/41');
    expect($retry->hasHeader('Set-Cookie'))->toBeFalse();
    expect($retry->hasHeader('X-Request-Id'))->toBeFalse();
});

test('a repeated header keeps each value in a replay', function () {
    $a = app(['headers' => ['Link' => ['<a>; rel="one"', '<b>; rel="two"']]]);
    send($a, post());
    expect(send($a, post())->getHeader('Link'))->toBe(['<a>; rel="one"', '<b>; rel="two"']);
});

test('saveHeaders keeps more headers', function () {
    $a = app(['headers' => ['X-Request-Id' => 'r1']], ['saveHeaders' => ['X-Request-Id']]);
    send($a, post());
    expect(send($a, post())->getHeaderLine('X-Request-Id'))->toBe('r1');
});

test('a response over maxResponseBytes replays its status and headers with an empty body', function () {
    $a = app(['body' => str_repeat('x', 2_000), 'headers' => ['Location' => '/orders/41']], ['maxResponseBytes' => 1_000]);
    $first = send($a, post());
    expect(strlen((string) $first->getBody()))->toBe(2_000);
    $retry = send($a, post());
    expect($retry->getStatusCode())->toBe(201);
    expect($retry->getHeaderLine('Location'))->toBe('/orders/41');
    expect((string) $retry->getBody())->toBe('');
});

test('a body over maxBodyBytes passes with no protection, and reports too-large', function () {
    $a = app([], ['maxBodyBytes' => 10]);
    send($a, post(['note' => 'a long body']));
    send($a, post(['note' => 'a long body']));
    expect($a->handler->count)->toBe(2);
    expect(eventTypes($a))->toContain('too-large');
});

test('a Content-Length over maxBodyBytes passes with no read of the body', function () {
    $a = app([], ['maxBodyBytes' => 10]);
    send($a, post(['a' => 1])->withHeader('Content-Length', '100'));
    expect(eventTypes($a))->toBe(['too-large']);
});

test('the handler gets the body', function () {
    $a = app();
    $response = send($a, post(['qty' => 3]));
    expect(json_decode((string) $response->getBody(), true)['echo'])->toBe('{"qty":3}');
});

test('the client gets the full body of the handler after the middleware reads it', function () {
    $a = app(['body' => '{"id":41}']);
    expect((string) send($a, post())->getBody())->toBe('{"id":41}');
});

test('two multipart requests with other boundaries are the same request', function () {
    $a = app();
    $form = fn (string $boundary, string $qty = '1') => post(
        implode("\r\n", [
            "--{$boundary}",
            'Content-Disposition: form-data; name="sku"',
            '',
            'TBL-OAK-180',
            "--{$boundary}",
            'Content-Disposition: form-data; name="qty"',
            '',
            $qty,
            "--{$boundary}--",
            '',
        ]),
        ['Content-Type' => "multipart/form-data; boundary={$boundary}", 'Idempotency-Key' => KEY],
    );
    send($a, $form('one-boundary'));
    expect(send($a, $form('another-boundary'))->getHeaderLine('Idempotent-Replayed'))->toBe('true');
    expect(send($a, $form('third-boundary', '2'))->getStatusCode())->toBe(422);
    expect($a->handler->count)->toBe(1);
});

test('a multipart request that PHP parsed uses its fields and files', function () {
    $a = app();
    $file = tempnam(sys_get_temp_dir(), 'fw-idem');
    file_put_contents($file, 'Leave at the door.');
    $parsed = fn (string $qty) => post('', [
        'Content-Type' => 'multipart/form-data; boundary=----FormBoundaryA1b2C3d4',
        'Content-Length' => '400',
        'Idempotency-Key' => KEY,
    ])->withParsedBody(['sku' => 'TBL-OAK-180', 'qty' => $qty])
        ->withUploadedFiles(['note' => new UploadedFile($file, 18, UPLOAD_ERR_OK, 'note.txt', 'text/plain')]);

    send($a, $parsed('1'));
    expect(send($a, $parsed('1'))->getHeaderLine('Idempotent-Replayed'))->toBe('true');
    expect(send($a, $parsed('2'))->getStatusCode())->toBe(422);
    expect($a->handler->count)->toBe(1);
    unlink($file);
});

test('FR-9 of the protocol: the anonymous scope on a required route is reported one time', function () {
    $a = app([], ['required' => ['/payments', '/refunds']]);
    send($a, post([], null, '/payments'));
    send($a, post([], null, '/refunds'));
    expect(array_count_values(eventTypes($a))['anonymous-scope'])->toBe(1);
});

test('an optional route with the anonymous scope reports nothing', function () {
    $a = app();
    send($a, post());
    expect(eventTypes($a))->not->toContain('anonymous-scope');
});

test('a required route with a user reports nothing', function () {
    $a = app([], ['required' => true, 'scope' => fn () => '42']);
    send($a, post());
    expect(eventTypes($a))->not->toContain('anonymous-scope');
});

test('each event has the route, a hashed store key and a duration', function () {
    $a = app();
    send($a, post());
    $event = $a->events[0];
    expect($event->method)->toBe('POST');
    expect($event->path)->toBe('/orders');
    expect($event->storeKey)->toMatch('/^[0-9a-f]{64}$/');
    expect($event->duration)->toBeGreaterThanOrEqual(0.0);
});

test('a percent-encoded path is the path as received', function () {
    $a = app();
    send($a, post([], null, '/orders/caf%C3%A9'));
    expect($a->events[0]->path)->toBe('/orders/caf%C3%A9');
});
