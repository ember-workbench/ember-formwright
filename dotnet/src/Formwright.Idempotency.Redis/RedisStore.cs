using System.Buffers;
using System.Globalization;
using System.Text.Json;
using StackExchange.Redis;

namespace Formwright.Idempotency.Redis;

/// <summary>The options of <see cref="RedisStore"/>.</summary>
public sealed class RedisStoreOptions
{
    /// <summary>The prefix of each Redis key. The default is <c>idempotency:</c>.</summary>
    public string Prefix { get; set; } = "idempotency:";

    /// <summary>The Redis database. The default, -1, is the default database of the connection.</summary>
    public int Database { get; set; } = -1;
}

/// <summary>
/// A store in Redis, for an app with more than one process. Each record is one string key,
/// <c>idempotency:&lt;storeKey&gt;</c>, with a JSON value of a fixed shape, so that the
/// middlewares of two languages can share one store:
/// <c>{"v":1,"state":"in-flight"|"completed","fingerprint":"…","token":"…","response":{"status":201,"headers":[["location","/orders/41"]],"body":"&lt;base64&gt;"}}</c>.
/// Redis expires the key: the lock timeout in flight, the ttl when completed.
/// </summary>
public sealed class RedisStore : IIdempotencyStore
{
    // A claim retries when the record that blocked it is gone before the read.
    private const int Attempts = 5;

    // Completes an in-flight record with the token of the caller. ARGV: token, response JSON, ttl in ms.
    private const string CompleteScript = """
        local value = redis.call('GET', KEYS[1])
        if not value then return 0 end
        local record = cjson.decode(value)
        if record.state ~= 'in-flight' or record.token ~= ARGV[1] then return 0 end
        redis.call('SET', KEYS[1], '{"v":1,"state":"completed","fingerprint":' .. cjson.encode(record.fingerprint) .. ',"token":' .. cjson.encode(record.token) .. ',"response":' .. ARGV[2] .. '}', 'PX', ARGV[3])
        return 1
        """;

    // Deletes an in-flight record with the token of the caller. ARGV: token.
    private const string ReleaseScript = """
        local value = redis.call('GET', KEYS[1])
        if not value then return 0 end
        local record = cjson.decode(value)
        if record.state ~= 'in-flight' or record.token ~= ARGV[1] then return 0 end
        redis.call('DEL', KEYS[1])
        return 1
        """;

    private readonly IConnectionMultiplexer _redis;
    private readonly string _prefix;
    private readonly int _database;

    /// <summary>A store on a Redis connection.</summary>
    /// <param name="redis">The connection. Share one for the app.</param>
    /// <param name="options">The prefix and the database.</param>
    public RedisStore(IConnectionMultiplexer redis, RedisStoreOptions? options = null)
    {
        ArgumentNullException.ThrowIfNull(redis);
        _redis = redis;
        _prefix = options?.Prefix ?? "idempotency:";
        _database = options?.Database ?? -1;
    }

    /// <inheritdoc />
    public async Task<ClaimResult> ClaimAsync(string storeKey, string fingerprint, TimeSpan lockTimeout, CancellationToken cancellationToken = default)
    {
        var db = _redis.GetDatabase(_database);
        RedisKey key = _prefix + storeKey;
        for (var attempt = 0; attempt < Attempts; attempt++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var token = StoreTokens.New();
            if (await db.StringSetAsync(key, InFlightJson(fingerprint, token), lockTimeout, When.NotExists).ConfigureAwait(false))
                return new ClaimResult.Claimed(token);
            var value = await db.StringGetAsync(key).ConfigureAwait(false);
            if (!value.IsNull) return Parse(value!);
        }
        throw new InvalidOperationException($"The Redis store could not claim {key} in {Attempts} attempts.");
    }

    /// <inheritdoc />
    public Task CompleteAsync(string storeKey, string token, SavedResponse response, TimeSpan ttl, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(response);
        var milliseconds = Math.Max(1L, (long)Math.Ceiling(ttl.TotalMilliseconds));
        return _redis.GetDatabase(_database).ScriptEvaluateAsync(
            CompleteScript,
            [_prefix + storeKey],
            [token, ResponseJson(response), milliseconds.ToString(CultureInfo.InvariantCulture)]);
    }

    /// <inheritdoc />
    public Task ReleaseAsync(string storeKey, string token, CancellationToken cancellationToken = default) =>
        _redis.GetDatabase(_database).ScriptEvaluateAsync(ReleaseScript, [_prefix + storeKey], [token]);

    private static byte[] InFlightJson(string fingerprint, string token) =>
        Json(writer =>
        {
            writer.WriteStartObject();
            writer.WriteNumber("v", 1);
            writer.WriteString("state", "in-flight");
            writer.WriteString("fingerprint", fingerprint);
            writer.WriteString("token", token);
            writer.WriteEndObject();
        });

    private static byte[] ResponseJson(SavedResponse response) =>
        Json(writer =>
        {
            writer.WriteStartObject();
            writer.WriteNumber("status", response.Status);
            writer.WritePropertyName("headers");
            StoreJson.WriteHeaders(writer, response.Headers);
            writer.WriteBase64String("body", response.Body);
            writer.WriteEndObject();
        });

    private static byte[] Json(Action<Utf8JsonWriter> write)
    {
        var buffer = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(buffer)) write(writer);
        return buffer.WrittenSpan.ToArray();
    }

    private static ClaimResult Parse(byte[] value)
    {
        using var document = JsonDocument.Parse(value);
        var record = document.RootElement;
        var fingerprint = record.GetProperty("fingerprint").GetString()!;
        if (record.GetProperty("state").GetString() != "completed") return new ClaimResult.InFlight(fingerprint);
        var response = record.GetProperty("response");
        return new ClaimResult.Completed(
            fingerprint,
            new SavedResponse(
                response.GetProperty("status").GetInt32(),
                StoreJson.ReadHeaders(response.GetProperty("headers")),
                response.GetProperty("body").GetBytesFromBase64()));
    }
}

/// <summary>Reads a Redis URL, such as the value of <c>REDIS_URL</c> on many hosts.</summary>
public static class RedisUrls
{
    /// <summary>
    /// The StackExchange.Redis options of a URL:
    /// <c>redis://[[user]:password@]host[:port][/database]</c>, or <c>rediss://</c> for TLS.
    /// </summary>
    /// <param name="url">The URL.</param>
    /// <returns>The options for <c>ConnectionMultiplexer.ConnectAsync</c>.</returns>
    public static ConfigurationOptions ToConfigurationOptions(string url)
    {
        var uri = new Uri(url);
        // The message has the scheme only: the URL can hold a password.
        if (uri.Scheme is not ("redis" or "rediss"))
            throw new ArgumentException($"Not a Redis URL: the scheme is {uri.Scheme}, not redis or rediss.", nameof(url));
        var options = new ConfigurationOptions { Ssl = uri.Scheme == "rediss" };
        options.EndPoints.Add(uri.Host, uri.Port > 0 ? uri.Port : 6379);
        if (uri.UserInfo.Length > 0)
        {
            var userInfo = uri.UserInfo.Split(':', 2);
            if (userInfo[0].Length > 0) options.User = Uri.UnescapeDataString(userInfo[0]);
            if (userInfo.Length > 1) options.Password = Uri.UnescapeDataString(userInfo[1]);
        }
        var database = uri.AbsolutePath.Trim('/');
        if (database.Length > 0) options.DefaultDatabase = int.Parse(database, CultureInfo.InvariantCulture);
        return options;
    }
}
