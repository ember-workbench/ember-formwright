<?php

declare(strict_types=1);

// The config tree, the stores, the migration and the prune command of the bundle.

use Formwright\Idempotency\IdempotencyEngine;
use Formwright\Idempotency\SavedResponse;
use Formwright\Idempotency\Store\IdempotencyStore;
use Formwright\Idempotency\Store\MemoryStore;
use Formwright\Idempotency\Store\PdoStore;
use Formwright\Idempotency\Store\RedisStore;
use Formwright\Idempotency\Symfony\Tests\TestKernel;
use Symfony\Bundle\FrameworkBundle\Console\Application;
use Symfony\Component\Config\Definition\Exception\InvalidConfigurationException;
use Symfony\Component\Console\Tester\ApplicationTester;

/** A new SQLite file for DoctrineBundle. */
function database(): string
{
    is_dir(TestKernel::folder()) || mkdir(TestKernel::folder(), 0777, true);
    $file = TestKernel::folder().'/'.bin2hex(random_bytes(6)).'.sqlite';
    touch($file);

    return $file;
}

/** Runs a console command of the app. */
function console(TestKernel $kernel, array $input): ApplicationTester
{
    $application = new Application($kernel);
    $application->setAutoExit(false);
    $tester = new ApplicationTester($application);
    $tester->run($input, ['decorated' => false]);

    return $tester;
}

test('the options have the defaults of the protocol', function () {
    $options = service(app(), IdempotencyEngine::class)->options();
    expect($options->methods)->toBe(['POST', 'PATCH']);
    expect($options->required)->toBeFalse();
    expect($options->ttl)->toBe(86_400_000);
    expect($options->lockTimeout)->toBe(60_000);
    expect($options->saveServerErrors)->toBeFalse();
    expect($options->maxBodyBytes)->toBe(10_485_760);
    expect($options->maxResponseBytes)->toBe(1_048_576);
    expect($options->saveHeaders)->toBe([]);
});

test('the config sets each option', function () {
    $options = service(app([
        'store' => 'memory',
        'methods' => ['post', 'PUT'],
        'required' => ['/payments'],
        'ttl' => 2000,
        'lock_timeout' => 1000,
        'save_server_errors' => true,
        'max_body_bytes' => 2048,
        'max_response_bytes' => 1024,
        'save_headers' => ['X-Saved'],
    ]), IdempotencyEngine::class)->options();
    expect($options->methods)->toBe(['POST', 'PUT']);
    expect($options->required)->toBe(['/payments']);
    expect([$options->ttl, $options->lockTimeout, $options->maxBodyBytes, $options->maxResponseBytes])->toBe([2000, 1000, 2048, 1024]);
    expect($options->saveServerErrors)->toBeTrue();
    expect($options->saveHeaders)->toBe(['X-Saved']);
});

test('the config refuses an option that does not exist', function () {
    app(['store' => 'memory', 'lock_timout' => 1000]);
})->throws(InvalidConfigurationException::class);

test('the required option is true, false or a list of paths', function () {
    app(['store' => 'memory', 'required' => 'yes']);
})->throws(InvalidConfigurationException::class);

test('the memory store', function () {
    expect(service(app(), IdempotencyStore::class))->toBeInstanceOf(MemoryStore::class);
});

test('the default store is doctrine: a table of the default Doctrine connection', function () {
    $app = app([], database());
    $store = service($app, IdempotencyStore::class);
    expect($store)->toBeInstanceOf(PdoStore::class);
    $store->createTable();
    $claim = $store->claim(str_repeat('a', 64), str_repeat('b', 64), 1000);
    expect($claim->outcome)->toBe('claimed');
    $rows = service($app, 'doctrine.dbal.default_connection')->fetchAllAssociative('SELECT store_key, state FROM idempotency_records');
    expect($rows)->toBe([['store_key' => str_repeat('a', 64), 'state' => 'in-flight']]);
});

test('the table option names the table', function () {
    $app = app(['table' => 'idem_records'], database());
    $store = service($app, IdempotencyStore::class);
    $store->createTable();
    $store->claim(str_repeat('a', 64), str_repeat('b', 64), 1000);
    expect(service($app, 'doctrine.dbal.default_connection')->fetchOne('SELECT COUNT(*) FROM idem_records'))->toBe(1);
});

test('the doctrine store needs DoctrineBundle', function () {
    app(['store' => 'doctrine']);
})->throws(LogicException::class, 'DoctrineBundle');

test('the migration makes the table of the doctrine store', function () {
    $file = database();
    $app = app([], $file);
    $tester = console($app, ['command' => 'doctrine:migrations:migrate', '--no-interaction' => true]);
    expect($tester->getStatusCode())->toBe(0);
    $connection = service($app, 'doctrine.dbal.default_connection');
    $columns = array_column($connection->fetchAllAssociative('PRAGMA table_info(idempotency_records)'), 'type', 'name');
    expect($columns)->toBe([
        'store_key' => 'CHAR(64)',
        'fingerprint' => 'CHAR(64)',
        'state' => 'VARCHAR(16)',
        'token' => 'VARCHAR(64)',
        'status' => 'INTEGER',
        'headers' => 'TEXT',
        'body' => 'BLOB',
        'expires_at' => 'BIGINT',
    ]);
    $indexes = array_column($connection->fetchAllAssociative('PRAGMA index_list(idempotency_records)'), 'name');
    expect($indexes)->toContain('idempotency_records_expires_at_index');

    $store = service($app, IdempotencyStore::class);
    $claim = $store->claim(str_repeat('a', 64), str_repeat('b', 64), 1000);
    $store->complete(str_repeat('a', 64), $claim->token, new SavedResponse(201, [['content-type', 'text/plain']], "\x00\xff"), 1000);
    expect($store->claim(str_repeat('a', 64), str_repeat('b', 64), 1000)->response->body)->toBe("\x00\xff");

    // A new app: the migrations of one console run are frozen.
    $down = console(app([], $file), ['command' => 'doctrine:migrations:migrate', 'version' => 'first', '--no-interaction' => true]);
    expect($down->getStatusCode())->toBe(0);
    expect($connection->createSchemaManager()->tablesExist(['idempotency_records']))->toBeFalse();
});

test('the redis store connects to redis_url', function () {
    // Database 5: a store that ignores redis_url writes to database 0.
    $url = rtrim(getenv('FW_IDEM_REDIS_URL') ?: 'redis://127.0.0.1:6379', '/').'/5';
    $prefix = 'idempotency:test-'.bin2hex(random_bytes(4)).':';
    $store = service(app(['store' => 'redis', 'redis_url' => $url, 'prefix' => $prefix]), IdempotencyStore::class);
    expect($store)->toBeInstanceOf(RedisStore::class);
    $key = str_repeat('e', 64);
    $claim = $store->claim($key, str_repeat('f', 64), 60_000);
    expect($claim->outcome)->toBe('claimed');
    $redis = new Predis\Client($url);
    expect($redis->exists($prefix.$key))->toBe(1);
    $store->release($key, $claim->token);
    expect($redis->exists($prefix.$key))->toBe(0);
});

test('the redis store uses the client service of redis_client', function () {
    $app = app(['store' => 'redis', 'redis_client' => 'test.redis', 'prefix' => 'idempotency:test-'.bin2hex(random_bytes(4)).':']);
    $store = service($app, IdempotencyStore::class);
    expect($store)->toBeInstanceOf(RedisStore::class);
    // The store gets the client at its first command, so a request with no key does not connect.
    expect($app->getContainer()->initialized('test.redis'))->toBeFalse();
    $key = str_repeat('c', 64);
    expect($store->claim($key, str_repeat('d', 64), 1000)->outcome)->toBe('claimed');
    expect($app->getContainer()->initialized('test.redis'))->toBeTrue();
    expect($store->claim($key, str_repeat('d', 64), 1000)->outcome)->toBe('in-flight');
});

test('the redis store needs redis_url or redis_client', function () {
    app(['store' => 'redis']);
})->throws(InvalidConfigurationException::class, 'redis_url');

test('another store value is the id of a store service', function () {
    $app = app(['store' => 'test.store']);
    expect(service($app, IdempotencyStore::class))->toBe(service($app, 'test.store'));
});

test('idempotency:prune deletes the expired rows of the doctrine store', function () {
    $app = app([], database());
    $store = service($app, IdempotencyStore::class);
    $store->createTable();
    $store->claim(str_repeat('a', 64), str_repeat('b', 64), -1);
    $tester = console($app, ['command' => 'idempotency:prune']);
    expect($tester->getStatusCode())->toBe(0);
    expect($tester->getDisplay())->toContain('Deleted 1 expired idempotency record(s).');
});

test('idempotency:prune says when the store has no rows', function () {
    $tester = console(app(['store' => 'memory']), ['command' => 'idempotency:prune']);
    expect($tester->getStatusCode())->toBe(0);
    expect($tester->getDisplay())->toContain('The idempotency store has no rows to prune.');
});
