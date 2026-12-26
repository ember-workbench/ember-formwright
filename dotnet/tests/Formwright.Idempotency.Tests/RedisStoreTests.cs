using System.Text;
using System.Text.Json;
using Formwright.Idempotency.Redis;
using StackExchange.Redis;

namespace Formwright.Idempotency.Tests;

public class RedisStoreTests : StoreSuite
{
    // A random prefix for each test class run: the Redis server is shared.
    private readonly string _prefix = $"fw-idem-dotnet-test:{Guid.NewGuid():N}:";

    protected override async Task<StoreUnderTest> OpenAsync()
    {
        var (first, second) = await Services.RedisAsync();
        var options = new RedisStoreOptions { Prefix = _prefix };
        return new StoreUnderTest(new RedisStore(first, options), new RedisStore(second, options), null);
    }

    [Fact]
    public async Task TheRecordIsJsonOfTheSharedShape()
    {
        var (redis, _) = await Services.RedisAsync();
        var store = new RedisStore(redis, new RedisStoreOptions { Prefix = _prefix });
        var key = NewKey();
        var print = IdempotencyProtocol.Sha256Hex("print");
        var claim = Assert.IsType<ClaimResult.Claimed>(await store.ClaimAsync(key, print, TimeSpan.FromMinutes(1), Ct));

        var db = redis.GetDatabase();
        var inFlight = (string)(await db.StringGetAsync(_prefix + key))!;
        Assert.Equal($"{{\"v\":1,\"state\":\"in-flight\",\"fingerprint\":\"{print}\",\"token\":\"{claim.Token}\"}}", inFlight);
        var ttl = await db.KeyTimeToLiveAsync(_prefix + key);
        Assert.InRange(ttl!.Value, TimeSpan.FromSeconds(50), TimeSpan.FromMinutes(1));

        var response = new SavedResponse(201, [new("location", "/orders/41")], Encoding.UTF8.GetBytes("{\"id\":41}"));
        await store.CompleteAsync(key, claim.Token, response, TimeSpan.FromHours(24), Ct);
        var completed = (string)(await db.StringGetAsync(_prefix + key))!;
        Assert.Equal(
            $"{{\"v\":1,\"state\":\"completed\",\"fingerprint\":\"{print}\",\"token\":\"{claim.Token}\",\"response\":{{\"status\":201,\"headers\":[[\"location\",\"/orders/41\"]],\"body\":\"eyJpZCI6NDF9\"}}}}",
            completed);
        using var json = JsonDocument.Parse(completed);
        Assert.Equal("{\"id\":41}", Encoding.UTF8.GetString(json.RootElement.GetProperty("response").GetProperty("body").GetBytesFromBase64()));
        Assert.InRange((await db.KeyTimeToLiveAsync(_prefix + key))!.Value, TimeSpan.FromHours(23), TimeSpan.FromHours(24));
    }

    [Fact]
    public void TheDefaultPrefixIsIdempotency() => Assert.Equal("idempotency:", new RedisStoreOptions().Prefix);

    [Theory]
    [InlineData("redis://127.0.0.1:6379", "127.0.0.1:6379", null, null, false, null)]
    [InlineData("redis://:secret@cache.example.com:6380/2", "cache.example.com:6380", null, "secret", false, 2)]
    [InlineData("rediss://user:p%40ss@cache.example.com", "cache.example.com:6379", "user", "p@ss", true, null)]
    public void ReadsARedisUrl(string url, string endpoint, string? user, string? password, bool ssl, int? database)
    {
        var options = RedisUrls.ToConfigurationOptions(url);
        Assert.Equal(endpoint, Assert.Single(options.EndPoints).ToString()?.Replace("Unspecified/", ""));
        Assert.Equal(user, options.User);
        Assert.Equal(password, options.Password);
        Assert.Equal(ssl, options.Ssl);
        Assert.Equal(database, options.DefaultDatabase);
    }

    [Fact]
    public void TheErrorForAnotherSchemeDoesNotShowThePassword()
    {
        var error = Assert.Throws<ArgumentException>(() => RedisUrls.ToConfigurationOptions("http://user:hunter2@cache.example.com"));
        Assert.DoesNotContain("hunter2", error.Message, StringComparison.Ordinal);
        Assert.Contains("http", error.Message, StringComparison.Ordinal);
    }
}
