<?php

declare(strict_types=1);

namespace Formwright\Idempotency\Symfony;

use Formwright\Idempotency\Defaults;
use Formwright\Idempotency\HttpFoundation\HttpFoundationAdapter;
use Formwright\Idempotency\IdempotencyEngine;
use Formwright\Idempotency\Store\IdempotencyStore;
use Formwright\Idempotency\Store\MemoryStore;
use Formwright\Idempotency\Store\RedisStore;
use LogicException;
use Symfony\Component\Config\Definition\Configurator\DefinitionConfigurator;
use Symfony\Component\Console\Command\Command;
use Symfony\Component\DependencyInjection\ContainerBuilder;
use Symfony\Component\DependencyInjection\Loader\Configurator\ContainerConfigurator;
use Symfony\Component\HttpKernel\Bundle\AbstractBundle;

use function Symfony\Component\DependencyInjection\Loader\Configurator\service;
use function Symfony\Component\DependencyInjection\Loader\Configurator\service_closure;

/**
 * The Idempotency-Key header for Symfony: each POST and PATCH with a key runs one time.
 *
 *     # config/packages/formwright_idempotency.yaml
 *     formwright_idempotency:
 *         store: doctrine
 *
 * The bundle adds an event subscriber (kernel.request, kernel.response and kernel.exception),
 * the store of the config, the migration of the doctrine store, and the command
 * `idempotency:prune`.
 */
final class FormwrightIdempotencyBundle extends AbstractBundle
{
    protected string $extensionAlias = 'formwright_idempotency';

    /** The options of the config that go to the engine. */
    private const ENGINE_OPTIONS = [
        'methods',
        'required',
        'ttl',
        'lock_timeout',
        'save_server_errors',
        'max_body_bytes',
        'max_response_bytes',
        'save_headers',
    ];

    public function configure(DefinitionConfigurator $definition): void
    {
        $isRequired = fn (mixed $value) => is_bool($value)
            || (is_array($value) && array_is_list($value) && array_filter($value, 'is_string') === $value);

        $definition->rootNode()
            ->children()
                ->scalarNode('store')
                    ->info('doctrine, redis, memory, or the id of a service that implements IdempotencyStore.')
                    ->defaultValue('doctrine')
                    ->cannotBeEmpty()
                ->end()
                ->scalarNode('connection')
                    ->info('The Doctrine DBAL connection of the doctrine store. The default is the default connection.')
                    ->defaultNull()
                ->end()
                ->scalarNode('table')
                    ->info('The table of the doctrine store.')
                    ->defaultValue('idempotency_records')
                    ->cannotBeEmpty()
                ->end()
                ->scalarNode('redis_url')
                    ->info('The URL of the redis store, for example %env(REDIS_URL)%.')
                    ->defaultNull()
                ->end()
                ->scalarNode('redis_client')
                    ->info('The id of a Redis or Predis\Client service, for the redis store.')
                    ->defaultNull()
                ->end()
                ->scalarNode('prefix')
                    ->info('The prefix of the keys of the redis store.')
                    ->defaultValue('idempotency:')
                ->end()
                ->arrayNode('methods')
                    ->info('The methods to protect.')
                    ->scalarPrototype()->end()
                    ->defaultValue(Defaults::METHODS)
                    ->performNoDeepMerging()
                ->end()
                ->variableNode('required')
                    ->info('Refuse a request with no key: true, false, or a list of paths.')
                    ->defaultFalse()
                    ->validate()
                        ->ifTrue(fn (mixed $value) => ! $isRequired($value))
                        ->thenInvalid('required must be true, false or a list of paths, not %s.')
                    ->end()
                ->end()
                ->integerNode('ttl')
                    ->info('How long a completed record stays, in milliseconds.')
                    ->defaultValue(Defaults::TTL)
                    ->min(1)
                ->end()
                ->integerNode('lock_timeout')
                    ->info('How long an in-flight record stays, in milliseconds.')
                    ->defaultValue(Defaults::LOCK_TIMEOUT)
                    ->min(1)
                ->end()
                ->booleanNode('save_server_errors')
                    ->info('Save a 5xx response too.')
                    ->defaultFalse()
                ->end()
                ->integerNode('max_body_bytes')
                    ->info('A bigger request body passes with no protection.')
                    ->defaultValue(Defaults::MAX_BODY_BYTES)
                    ->min(0)
                ->end()
                ->integerNode('max_response_bytes')
                    ->info('A bigger response is replayed with an empty body.')
                    ->defaultValue(Defaults::MAX_RESPONSE_BYTES)
                    ->min(0)
                ->end()
                ->arrayNode('save_headers')
                    ->info('More response headers to keep.')
                    ->scalarPrototype()->end()
                    ->defaultValue([])
                    ->performNoDeepMerging()
                ->end()
                ->scalarNode('scope')
                    ->info('The id of a service that gives the principal of a request: (Request): string|int|null. The default is the user identifier of the security token.')
                    ->defaultNull()
                ->end()
                ->scalarNode('on_event')
                    ->info('The id of a service that gets each IdempotencyEvent. The default writes to the logger.')
                    ->defaultNull()
                ->end()
            ->end()
            ->validate()
                ->ifTrue(fn (array $config) => $config['store'] === 'redis' && $config['redis_url'] === null && $config['redis_client'] === null)
                ->thenInvalid('The redis store needs redis_url or redis_client.')
            ->end();
    }

    public function prependExtension(ContainerConfigurator $container, ContainerBuilder $builder): void
    {
        if ($builder->hasExtension('doctrine_migrations')) {
            $builder->prependExtensionConfig('doctrine_migrations', [
                'migrations_paths' => ['Formwright\Idempotency\Symfony\Migrations' => dirname(__DIR__).'/migrations'],
            ]);
        }
    }

    /**
     * @param  array<string, mixed>  $config
     */
    public function loadExtension(array $config, ContainerConfigurator $container, ContainerBuilder $builder): void
    {
        $services = $container->services();
        $store = 'formwright_idempotency.store';

        switch ($config['store']) {
            case 'doctrine':
                // The container of loadExtension has no other extension, so read the bundles.
                $bundles = $builder->hasParameter('kernel.bundles') ? (array) $builder->getParameter('kernel.bundles') : [];
                if (! isset($bundles['DoctrineBundle'])) {
                    throw new LogicException('The doctrine store of formwright_idempotency needs DoctrineBundle. Install doctrine/doctrine-bundle, or set the store to redis, memory or a service id.');
                }
                $connection = $config['connection'] === null ? 'database_connection' : "doctrine.dbal.{$config['connection']}_connection";
                $services->set($store, IdempotencyStore::class)
                    ->factory([StoreFactory::class, 'doctrine'])
                    ->args([service($connection), $config['table']]);
                break;
            case 'redis':
                if ($config['redis_client'] !== null) {
                    // A closure: the store gets the client at its first command.
                    $services->set($store, RedisStore::class)
                        ->args([service_closure($config['redis_client']), $config['prefix']]);
                } else {
                    $services->set($store, RedisStore::class)
                        ->factory([RedisStore::class, 'fromUrl'])
                        ->args(['redis://127.0.0.1:6379', $config['prefix']]);
                }
                break;
            case 'memory':
                $services->set($store, MemoryStore::class);
                break;
            default:
                $services->alias($store, $config['store']);
        }
        $services->alias(IdempotencyStore::class, $store)->public();

        $services->set('formwright_idempotency.engine', IdempotencyEngine::class)
            ->factory([StoreFactory::class, 'engine'])
            ->args([
                service($store),
                array_intersect_key($config, array_flip(self::ENGINE_OPTIONS)),
                service('logger')->nullOnInvalid(),
                $config['on_event'] === null ? null : service($config['on_event']),
            ])
            ->tag('monolog.logger', ['channel' => 'idempotency']);
        $services->alias(IdempotencyEngine::class, 'formwright_idempotency.engine')->public();

        $services->set('formwright_idempotency.adapter', HttpFoundationAdapter::class)
            ->args([service('formwright_idempotency.engine')]);
        $services->alias(HttpFoundationAdapter::class, 'formwright_idempotency.adapter')->public();

        if ($config['scope'] === null) {
            $services->set('formwright_idempotency.principal', SecurityPrincipal::class)
                ->args([service('security.token_storage')->nullOnInvalid()]);
            $principal = service('formwright_idempotency.principal');
        } else {
            $principal = service($config['scope']);
        }

        $services->set('formwright_idempotency.subscriber', IdempotencySubscriber::class)
            ->args([service('formwright_idempotency.adapter'), $principal])
            ->tag('kernel.event_subscriber');

        if (class_exists(Command::class)) {
            $services->set('formwright_idempotency.prune_command', PruneCommand::class)
                ->args([service($store)])
                ->tag('console.command', ['command' => 'idempotency:prune']);
        }
    }
}
