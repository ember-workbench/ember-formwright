using System.Text;
using Microsoft.Extensions.Logging;

namespace Formwright.Idempotency.Tests;

// The engine with no framework: the decisions of FR-6 to FR-9 of the protocol.
public class EngineTests
{
    private const string Key = "\"8e03978e-40d5-43e8-bc93-6894a57f9324\"";
    private static readonly byte[] Order = Encoding.UTF8.GetBytes("{\"sku\":\"TBL-OAK-180\",\"qty\":1}");

    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    private static (IdempotencyEngine Engine, List<IdempotencyEvent> Events, MemoryStore Store) Engine(Action<IdempotencyEngineOptions>? configure = null)
    {
        var events = new List<IdempotencyEvent>();
        var store = new MemoryStore();
        var options = new IdempotencyEngineOptions { Store = store, OnEvent = events.Add };
        configure?.Invoke(options);
        return (new IdempotencyEngine(options), events, store);
    }

    private static EngineRequest Request(
        string method = "POST",
        string path = "/orders",
        string? target = null,
        string? key = Key,
        byte[]? body = null,
        long? contentLength = null,
        string scope = "user:alice",
        bool endpointRequiresKey = false,
        Action? onRead = null) => new()
    {
        Method = method,
        Path = path,
        Target = target ?? path,
        Key = key,
        ContentType = "application/json",
        ContentLength = contentLength,
        EndpointRequiresKey = endpointRequiresKey,
        Scope = () => scope,
        ReadBody = (limit, _) =>
        {
            onRead?.Invoke();
            var bytes = body ?? Order;
            return ValueTask.FromResult(bytes.LongLength > limit ? null : bytes);
        },
    };

    private static SavedResponse Created(string text = "{\"id\":41}", params KeyValuePair<string, string>[] headers) =>
        new(201, [new("content-type", "application/json"), .. headers], Encoding.UTF8.GetBytes(text));

    [Fact]
    public async Task AMethodOutOfTheListPassesAndReadsNoBody()
    {
        var (engine, events, _) = Engine();
        var read = false;
        Assert.IsType<Begin.Pass>(await engine.BeginAsync(Request(method: "PUT", onRead: () => read = true), Ct));
        Assert.False(read);
        Assert.Empty(events);
        Assert.False(engine.Protects("put"));
        Assert.True(engine.Protects("patch"));
    }

    [Fact]
    public async Task AClaimThenASaveThenAReplay()
    {
        var (engine, events, store) = Engine();
        var proceed = Assert.IsType<Begin.Proceed>(await engine.BeginAsync(Request(), Ct));
        Assert.Equal(IdempotencyProtocol.StoreKey("user:alice", "POST", "/orders", "8e03978e-40d5-43e8-bc93-6894a57f9324"), proceed.Ticket.StoreKey);
        await engine.FinishAsync(proceed.Ticket, Created(), Ct);
        Assert.Equal(1, store.Count);

        var replay = Assert.IsType<Begin.Respond>(await engine.BeginAsync(Request(), Ct));
        Assert.Equal(201, replay.Response.Status);
        Assert.Equal("{\"id\":41}", Encoding.UTF8.GetString(replay.Response.Body));
        Assert.Contains(new KeyValuePair<string, string>("idempotent-replayed", "true"), replay.Response.Headers);
        Assert.Equal(["claimed", "saved", "replayed"], events.Select(e => e.Name));
    }

    [Fact]
    public async Task AnInFlightRecordGivesInProgressAndAnotherFingerprintGivesKeyReused()
    {
        var (engine, events, _) = Engine();
        Assert.IsType<Begin.Proceed>(await engine.BeginAsync(Request(), Ct));
        var busy = Assert.IsType<Begin.Respond>(await engine.BeginAsync(Request(), Ct));
        Assert.Equal(409, busy.Response.Status);
        Assert.Contains(new KeyValuePair<string, string>("retry-after", "1"), busy.Response.Headers);
        var reused = Assert.IsType<Begin.Respond>(await engine.BeginAsync(Request(target: "/orders?draft=1"), Ct));
        Assert.Equal(422, reused.Response.Status);
        Assert.Equal(["claimed", "in-progress", "key-reused"], events.Select(e => e.Name));
    }

    [Fact]
    public async Task ACompletedRecordWithAnotherFingerprintGivesKeyReusedWithItsStoreKey()
    {
        var (engine, events, _) = Engine();
        var proceed = Assert.IsType<Begin.Proceed>(await engine.BeginAsync(Request(method: "post"), Ct));
        Assert.Equal("POST", proceed.Ticket.Method);
        await engine.FinishAsync(proceed.Ticket, Created(), Ct);
        var reused = Assert.IsType<Begin.Respond>(await engine.BeginAsync(Request(body: [1, 2, 3]), Ct));
        Assert.Equal(422, reused.Response.Status);
        Assert.Equal(["claimed", "saved", "key-reused"], events.Select(e => e.Name));
        Assert.All(events, e =>
        {
            Assert.Equal(proceed.Ticket.StoreKey, e.StoreKey);
            Assert.Equal("POST", e.Method);
            Assert.Equal("/orders", e.Path);
        });
    }

    [Fact]
    public async Task AMissingKeyOnARequiredRouteIsReportedWithNoStoreKeyAndNoRead()
    {
        var (engine, events, _) = Engine(o => o.Required = true);
        var read = false;
        Assert.IsType<Begin.Respond>(await engine.BeginAsync(Request(key: null, onRead: () => read = true), Ct));
        Assert.False(read);
        var missing = Assert.Single(events);
        Assert.Equal("missing-key", missing.Name);
        Assert.Null(missing.StoreKey);
    }

    [Fact]
    public async Task ABodyAtTheLimitIsProtected()
    {
        var (engine, _, _) = Engine(o => o.MaxBodyBytes = Order.Length);
        Assert.IsType<Begin.Proceed>(await engine.BeginAsync(Request(contentLength: Order.Length), Ct));
    }

    [Fact]
    public async Task AnUnknownResultOfTheStoreIsAnError()
    {
        var engine = new IdempotencyEngine(new IdempotencyEngineOptions { Store = new UnknownStore() });
        var error = await Assert.ThrowsAsync<InvalidOperationException>(() => engine.BeginAsync(Request(), Ct));
        Assert.Contains("unknown claim result", error.Message, StringComparison.Ordinal);
    }

    /// <summary>A store that gives no result of the protocol.</summary>
    private sealed class UnknownStore : IIdempotencyStore
    {
        public Task<ClaimResult> ClaimAsync(string storeKey, string fingerprint, TimeSpan lockTimeout, CancellationToken cancellationToken = default) =>
            Task.FromResult<ClaimResult>(null!);

        public Task CompleteAsync(string storeKey, string token, SavedResponse response, TimeSpan ttl, CancellationToken cancellationToken = default) =>
            Task.CompletedTask;

        public Task ReleaseAsync(string storeKey, string token, CancellationToken cancellationToken = default) => Task.CompletedTask;
    }

    [Fact]
    public async Task TheRequiredOptionTakesABoolAListOrAFunction()
    {
        foreach (var required in new[] { true, (KeyRequirement)new[] { "/orders" }, KeyRequirement.When((path, method) => path == "/orders" && method == "POST") })
        {
            var (engine, _, _) = Engine(o => o.Required = required);
            var missing = Assert.IsType<Begin.Respond>(await engine.BeginAsync(Request(key: null), Ct));
            Assert.Equal(400, missing.Response.Status);
        }
        var (open, _, _) = Engine(o => o.Required = new[] { "/payments" });
        Assert.IsType<Begin.Pass>(await open.BeginAsync(Request(key: null), Ct));
        Assert.IsType<Begin.Respond>(await open.BeginAsync(Request(key: null, endpointRequiresKey: true), Ct));
    }

    [Fact]
    public async Task AnInvalidKeyIsRefusedBeforeTheBodyIsRead()
    {
        var (engine, events, _) = Engine();
        var read = false;
        var invalid = Assert.IsType<Begin.Respond>(await engine.BeginAsync(Request(key: "\"short\"", onRead: () => read = true), Ct));
        Assert.Equal(400, invalid.Response.Status);
        Assert.False(read);
        Assert.Null(Assert.Single(events).StoreKey);
    }

    [Fact]
    public async Task AContentLengthOverTheLimitPassesWithNoRead()
    {
        var (engine, events, _) = Engine(o => o.MaxBodyBytes = 10);
        var read = false;
        Assert.IsType<Begin.Pass>(await engine.BeginAsync(Request(contentLength: 11, onRead: () => read = true), Ct));
        Assert.False(read);
        Assert.IsType<Begin.Pass>(await engine.BeginAsync(Request(), Ct));
        Assert.Equal(["too-large", "too-large"], events.Select(e => e.Name));
    }

    [Theory]
    [InlineData(408, false, false)]
    [InlineData(425, false, false)]
    [InlineData(429, false, false)]
    [InlineData(500, false, false)]
    [InlineData(503, true, true)]
    [InlineData(404, false, true)]
    [InlineData(200, false, true)]
    public async Task FinishSavesOrReleasesByTheStatus(int status, bool saveServerErrors, bool saved)
    {
        var (engine, events, store) = Engine(o => o.SaveServerErrors = saveServerErrors);
        var proceed = Assert.IsType<Begin.Proceed>(await engine.BeginAsync(Request(), Ct));
        await engine.FinishAsync(proceed.Ticket, new SavedResponse(status, [], []), Ct);
        Assert.Equal(saved ? "saved" : "released", events[^1].Name);
        Assert.Equal(saved ? 1 : 0, store.Count);
    }

    [Fact]
    public async Task FinishKeepsOnlyTheSavedHeadersAndTheBodyUnderTheLimit()
    {
        var (engine, _, _) = Engine(o =>
        {
            o.MaxResponseBytes = 5;
            o.SaveHeaders = ["X-Total"];
        });
        var proceed = Assert.IsType<Begin.Proceed>(await engine.BeginAsync(Request(), Ct));
        await engine.FinishAsync(proceed.Ticket, Created("{\"id\":41}", new("Location", "/orders/41"), new("Set-Cookie", "a=b"), new("X-Total", "3"), new("X-Other", "1")), Ct);
        var replay = Assert.IsType<Begin.Respond>(await engine.BeginAsync(Request(), Ct)).Response;
        Assert.Empty(replay.Body);
        Assert.Equal(
            ["content-type", "location", "x-total", "idempotent-replayed"],
            replay.Headers.Select(h => h.Key));
    }

    [Fact]
    public async Task AbortReleasesTheRecord()
    {
        var (engine, events, store) = Engine();
        var proceed = Assert.IsType<Begin.Proceed>(await engine.BeginAsync(Request(), Ct));
        await engine.AbortAsync(proceed.Ticket, Ct);
        Assert.Equal(0, store.Count);
        Assert.IsType<Begin.Proceed>(await engine.BeginAsync(Request(), Ct));
        Assert.Equal(["claimed", "released", "claimed"], events.Select(e => e.Name));
    }

    [Fact]
    public async Task TheAnonymousScopeIsReportedOneTimeAndOnlyOnARequiredRoute()
    {
        var (engine, events, _) = Engine(o => o.Required = new[] { "/a", "/b" });
        await engine.BeginAsync(Request(path: "/c", scope: "anonymous"), Ct);
        await engine.BeginAsync(Request(path: "/b"), Ct);
        await engine.BeginAsync(Request(path: "/a", scope: "anonymous"), Ct);
        await engine.BeginAsync(Request(path: "/b", scope: "anonymous"), Ct);
        Assert.Equal("/a", Assert.Single(events, e => e.Type == IdempotencyEventType.AnonymousScope).Path);
    }

    [Fact]
    public async Task TheDefaultOnEventWritesDebugLinesAndWarnings()
    {
        var logs = new CapturingLoggerProvider();
        using var factory = LoggerFactory.Create(b => b.AddProvider(logs).SetMinimumLevel(LogLevel.Debug));
        var engine = new IdempotencyEngine(new IdempotencyEngineOptions { Store = new MemoryStore(), MaxBodyBytes = 5 }, factory.CreateLogger<IdempotencyEngine>());
        await engine.BeginAsync(Request(body: [1, 2, 3]), Ct);
        await engine.BeginAsync(Request(path: "/big"), Ct);
        Assert.Contains(logs.Lines, l => l.Level == LogLevel.Debug && l.Message.StartsWith("Idempotency claimed POST /orders", StringComparison.Ordinal));
        Assert.Contains(logs.Lines, l => l.Level == LogLevel.Warning && l.Message.StartsWith("Idempotency too-large POST /big", StringComparison.Ordinal));
    }

    [Fact]
    public void AnEngineNeedsAStore()
    {
        var error = Assert.Throws<ArgumentException>(() => new IdempotencyEngine(new IdempotencyEngineOptions()));
        Assert.Contains("Store", error.Message, StringComparison.Ordinal);
    }
}
