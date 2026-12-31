using System.Net.Http.Headers;
using System.Security.Claims;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Time.Testing;
using static Formwright.Idempotency.Tests.TestApp;

namespace Formwright.Idempotency.Tests;

// The ASP.NET Core middleware, against the requirements FR-6 to FR-13 and NFR-2 of the plan.
public class MiddlewareTests
{
    private static KeyValuePair<string, string> H(string name, string value) => new(name, value);

    [Fact]
    public async Task ANewKeyRunsTheHandlerOneTime()
    {
        await using var a = await StartAsync();
        var answer = await a.SendAsync();
        Assert.Equal(201, answer.Status);
        Assert.Null(answer.Replayed);
        Assert.Equal(41, JsonDocument.Parse(answer.Text).RootElement.GetProperty("id").GetInt32());
        Assert.Equal(1, a.Count);
        Assert.Equal([IdempotencyEventType.Claimed, IdempotencyEventType.Saved], a.Events.Select(e => e.Type));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task RecordCleanupHasADeadlineAfterRequestCancellation(bool abort)
    {
        using var request = new CancellationTokenSource();
        var store = new WaitingCleanupStore();
        var options = new IdempotencyOptions { Store = store };
        var context = new DefaultHttpContext { RequestAborted = request.Token };
        context.Request.Method = HttpMethods.Post;
        context.Request.Path = "/orders";
        context.Request.Headers[IdempotencyProtocol.IdempotencyHeader] = Key;
        var failure = new InvalidOperationException("The handler failed.");
        var middleware = new IdempotencyMiddleware(http =>
        {
            request.Cancel();
            Assert.True(http.RequestAborted.IsCancellationRequested);
            if (abort) throw failure;
            http.Response.StatusCode = StatusCodes.Status201Created;
            return Task.CompletedTask;
        }, new IdempotencyEngine(options), Microsoft.Extensions.Options.Options.Create(options));

        if (abort)
        {
            Assert.Same(failure, await Assert.ThrowsAsync<InvalidOperationException>(() => middleware.InvokeAsync(context)));
        }
        else
        {
            await middleware.InvokeAsync(context);
            Assert.Equal(StatusCodes.Status201Created, context.Response.StatusCode);
        }
        Assert.Equal<bool?>(abort, store.Released);
    }

    private sealed class WaitingCleanupStore : IIdempotencyStore
    {
        private readonly MemoryStore _store = new();
        public bool? Released { get; private set; }

        public Task<ClaimResult> ClaimAsync(string key, string fingerprint, TimeSpan lockTimeout, CancellationToken token)
            => _store.ClaimAsync(key, fingerprint, lockTimeout, token);

        public Task CompleteAsync(string key, string claim, SavedResponse response, TimeSpan ttl, CancellationToken token)
            => WaitAsync(token, released: false);

        public Task ReleaseAsync(string key, string claim, CancellationToken token) => WaitAsync(token, released: true);

        private async Task WaitAsync(CancellationToken token, bool released)
        {
            Assert.True(token.CanBeCanceled);
            Assert.False(token.IsCancellationRequested);
            var deadline = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            using var registration = token.Register(() => deadline.SetResult());
            await deadline.Task.WaitAsync(TimeSpan.FromSeconds(15), Ct);
            Released = released;
        }
    }

    [Fact]
    public async Task ARetryGetsTheSavedResponseAndTheHandlerDoesNotRun()
    {
        await using var a = await StartAsync();
        a.Headers.Add(H("Location", "/orders/41"));
        var first = await a.SendAsync();
        var retry = await a.SendAsync();
        Assert.Equal(201, retry.Status);
        Assert.Equal("/orders/41", retry.Header("Location"));
        Assert.Equal("true", retry.Replayed);
        Assert.Equal(first.Text, retry.Text);
        Assert.Equal(1, a.Count);
        Assert.Equal(IdempotencyEventType.Replayed, a.Events[^1].Type);
    }

    [Fact]
    public async Task ARetryDuringTheFirstRequestGets409WithRetryAfter()
    {
        await using var a = await StartAsync();
        a.Delay = 400;
        var first = a.SendAsync();
        await Task.Delay(100, Ct);
        var second = await a.SendAsync();
        Assert.Equal(409, second.Status);
        Assert.Equal("1", second.Header("Retry-After"));
        Assert.Equal($"{Docs}#in-progress", second.ProblemType);
        Assert.Equal("en", second.Header("Content-Language"));
        Assert.Equal(201, (await first).Status);
        Assert.Equal(1, a.Count);
    }

    [Fact]
    public async Task AKeyWithAnotherPayloadGets422AndTheHandlerDoesNotRun()
    {
        await using var a = await StartAsync();
        await a.SendAsync(body: "{\"qty\":1}");
        var reused = await a.SendAsync(body: "{\"qty\":2}");
        Assert.Equal(422, reused.Status);
        Assert.Equal($"{Docs}#key-reused", reused.ProblemType);
        Assert.Equal(1, a.Count);
    }

    [Fact]
    public async Task AnotherPayloadDuringTheFirstRequestAlsoGets422()
    {
        await using var a = await StartAsync();
        a.Delay = 300;
        var first = a.SendAsync(body: "{\"qty\":1}");
        await Task.Delay(100, Ct);
        Assert.Equal(422, (await a.SendAsync(body: "{\"qty\":2}")).Status);
        await first;
    }

    [Fact]
    public async Task AnotherQueryStringIsAnotherFingerprint()
    {
        await using var a = await StartAsync();
        await a.SendAsync(path: "/orders?draft=1");
        Assert.Equal(422, (await a.SendAsync(path: "/orders?draft=2")).Status);
    }

    [Fact]
    public async Task ARequiredRouteRefusesARequestWithNoKey()
    {
        await using var a = await StartAsync(o => o.Required = new[] { "/payments" });
        var answer = await a.SendAsync(path: "/payments", key: null);
        Assert.Equal(400, answer.Status);
        Assert.Equal($"{Docs}#missing-key", answer.ProblemType);
        Assert.Equal(0, a.Count);
        Assert.Equal(201, (await a.SendAsync(path: "/orders", key: null)).Status);
    }

    [Fact]
    public async Task RequiredTrueCoversEachRoute()
    {
        await using var a = await StartAsync(o => o.Required = true);
        Assert.Equal(400, (await a.SendAsync(key: null)).Status);
        Assert.Equal(400, (await a.SendAsync(path: "/other", key: null)).Status);
    }

    [Fact]
    public async Task RequireIdempotencyAndTheIdempotentAttributeRequireAKey()
    {
        await using var a = await StartAsync(map: (app, _) =>
        {
            app.MapPost("/payments", () => Results.Created("/payments/1", new { id = 1 })).RequireIdempotency();
            app.MapPost("/refunds", [Idempotent] () => Results.Created("/refunds/1", new { id = 1 }));
        });
        foreach (var path in new[] { "/payments", "/refunds" })
        {
            Assert.Equal($"{Docs}#missing-key", (await a.SendAsync(path: path, key: null)).ProblemType);
            var first = await a.SendAsync(path: path);
            Assert.Equal(201, first.Status);
            Assert.Equal("true", (await a.SendAsync(path: path)).Replayed);
        }
        Assert.Equal(201, (await a.SendAsync(path: "/orders", key: null)).Status);
    }

    [Fact]
    public async Task EachRouteRefusesAKeyOutOfTheFormat()
    {
        await using var a = await StartAsync();
        foreach (var rawKey in new[] { "\"abc\"", "\"abcdefghijklmnop\";a=1", "\"aaaaaaaaaaaaaaaa\", \"bbbbbbbbbbbbbbbb\"" })
        {
            var answer = await a.SendAsync(rawKey: rawKey);
            Assert.Equal(400, answer.Status);
            Assert.Equal($"{Docs}#invalid-key", answer.ProblemType);
        }
        Assert.Equal(0, a.Count);
    }

    [Fact]
    public async Task TwoHeaderLinesAreOneInvalidKey()
    {
        await using var a = await StartAsync();
        using var request = new HttpRequestMessage(HttpMethod.Post, "/orders") { Content = new StringContent(Order) };
        request.Headers.Add("Idempotency-Key", ["\"aaaaaaaaaaaaaaaa\"", "\"bbbbbbbbbbbbbbbb\""]);
        var answer = await Answer.FromAsync(await a.Client.SendAsync(request, Ct));
        Assert.Equal(400, answer.Status);
        Assert.Equal($"{Docs}#invalid-key", answer.ProblemType);
    }

    [Fact]
    public async Task ARouteThatIsNotRequiredRunsEachRequestWithNoKey()
    {
        await using var a = await StartAsync();
        Assert.Equal(201, (await a.SendAsync(key: null)).Status);
        Assert.Equal(201, (await a.SendAsync(key: null)).Status);
        Assert.Equal(201, (await a.SendAsync(rawKey: "")).Status);
        Assert.Equal(3, a.Count);
        Assert.Empty(a.Events);
    }

    [Fact]
    public async Task AMethodOutOfTheListRunsWithNoProtection()
    {
        await using var a = await StartAsync();
        Assert.Equal(201, (await a.SendAsync(method: "PUT")).Status);
        Assert.Null((await a.SendAsync(method: "PUT")).Replayed);
        Assert.Null((await a.SendAsync(method: "GET")).Replayed);
        Assert.Equal(3, a.Count);
    }

    [Fact]
    public async Task TheMethodsOptionAddsAMethod()
    {
        await using var a = await StartAsync(o => o.Methods = ["POST", "put"]);
        await a.SendAsync(method: "PUT");
        Assert.Equal("true", (await a.SendAsync(method: "PUT")).Replayed);
        Assert.Null((await a.SendAsync(method: "PATCH")).Replayed);
        Assert.Equal(2, a.Count);
    }

    [Fact]
    public async Task TheScopeHookGivesThePrincipal()
    {
        await using var a = await StartAsync(o => o.Scope = context => context.Request.Headers["X-User"].ToString());
        await a.SendAsync(headers: [H("X-User", "a")]);
        Assert.Null((await a.SendAsync(headers: [H("X-User", "b")])).Replayed);
        Assert.Equal("true", (await a.SendAsync(headers: [H("X-User", "a")])).Replayed);
        Assert.Equal(2, a.Count);
    }

    [Fact]
    public async Task TheDefaultScopeIsTheNameIdentifierOfTheUser()
    {
        await using var a = await StartAsync(before: app => app.Use((context, next) =>
        {
            if (context.Request.Headers.TryGetValue("X-Test-User", out var id))
                context.User = new ClaimsPrincipal(new ClaimsIdentity([new Claim(ClaimTypes.NameIdentifier, id.ToString())], "test"));
            return next(context);
        }));
        // The same Authorization header, two users: two records.
        await a.SendAsync(headers: [H("X-Test-User", "alice"), H("Authorization", "Bearer shared")]);
        Assert.Null((await a.SendAsync(headers: [H("X-Test-User", "bob"), H("Authorization", "Bearer shared")])).Replayed);
        Assert.Equal("true", (await a.SendAsync(headers: [H("X-Test-User", "alice"), H("Authorization", "Bearer other")])).Replayed);
        Assert.Equal(2, a.Count);
        var expected = IdempotencyProtocol.StoreKey("user:alice", "POST", "/orders", Key);
        Assert.Equal(expected, a.Events[0].StoreKey);
    }

    [Fact]
    public async Task WithNoUserTheAuthorizationHeaderIsTheScope()
    {
        await using var a = await StartAsync();
        await a.SendAsync(headers: [H("Authorization", "Bearer a")]);
        await a.SendAsync(headers: [H("Authorization", "Bearer b")]);
        Assert.Equal(2, a.Count);
        Assert.Equal("true", (await a.SendAsync(headers: [H("Authorization", "Bearer a")])).Replayed);
        Assert.Equal(2, a.Count);
        var scope = IdempotencyProtocol.DefaultScope(null, "Bearer a");
        Assert.Equal(IdempotencyProtocol.StoreKey(scope, "POST", "/orders", Key), a.Events[0].StoreKey);
    }

    [Fact]
    public async Task AKeyIsScopedToTheMethodAndThePath()
    {
        await using var a = await StartAsync();
        await a.SendAsync();
        await a.SendAsync(path: "/invoices");
        await a.SendAsync(method: "PATCH");
        Assert.Equal(3, a.Count);
    }

    [Fact]
    public async Task TheStoreKeyUsesThePathAsReceived()
    {
        await using var a = await StartAsync();
        await a.SendAsync(path: "/caf%C3%A9/orders?x=1");
        Assert.Equal("/caf%C3%A9/orders", a.Events[0].Path);
        Assert.Equal(IdempotencyProtocol.StoreKey("anonymous", "POST", "/caf%C3%A9/orders", Key), a.Events[0].StoreKey);
        Assert.Equal("true", (await a.SendAsync(path: "/caf%C3%A9/orders?x=1")).Replayed);
    }

    [Fact]
    public async Task AServerErrorReleasesTheKey()
    {
        await using var a = await StartAsync();
        var statuses = new Queue<int>([500, 201]);
        a.Status = () => statuses.Count > 0 ? statuses.Dequeue() : 201;
        Assert.Equal(500, (await a.SendAsync()).Status);
        var retry = await a.SendAsync();
        Assert.Equal(201, retry.Status);
        Assert.Null(retry.Replayed);
        Assert.Equal(2, a.Count);
        Assert.Contains(a.Events, e => e.Type == IdempotencyEventType.Released);
    }

    [Theory]
    [InlineData(408)]
    [InlineData(425)]
    [InlineData(429)]
    public async Task A408A425AndA429ReleaseTheKey(int status)
    {
        await using var a = await StartAsync(o => o.SaveServerErrors = true);
        var statuses = new Queue<int>([status, 201]);
        a.Status = () => statuses.Count > 0 ? statuses.Dequeue() : 201;
        Assert.Equal(status, (await a.SendAsync()).Status);
        Assert.Equal(201, (await a.SendAsync()).Status);
        Assert.Equal(2, a.Count);
    }

    [Fact]
    public async Task AnExceptionReleasesTheKeyAndGoesOnToTheFramework()
    {
        await using var a = await StartAsync();
        a.Throws = true;
        await Assert.ThrowsAnyAsync<Exception>(() => a.SendAsync());
        await Assert.ThrowsAnyAsync<Exception>(() => a.SendAsync());
        Assert.Equal(2, a.Count);
        Assert.Equal(
            [IdempotencyEventType.Claimed, IdempotencyEventType.Released, IdempotencyEventType.Claimed, IdempotencyEventType.Released],
            a.Events.Select(e => e.Type));
    }

    [Fact]
    public async Task SaveServerErrorsSavesA500()
    {
        await using var a = await StartAsync(o => o.SaveServerErrors = true);
        var statuses = new Queue<int>([500, 201]);
        a.Status = () => statuses.Count > 0 ? statuses.Dequeue() : 201;
        await a.SendAsync();
        var retry = await a.SendAsync();
        Assert.Equal(500, retry.Status);
        Assert.Equal("true", retry.Replayed);
        Assert.Equal(1, a.Count);
    }

    [Fact]
    public async Task A4xxOfTheHandlerIsSaved()
    {
        await using var a = await StartAsync();
        a.Status = () => 404;
        await a.SendAsync();
        var retry = await a.SendAsync();
        Assert.Equal(404, retry.Status);
        Assert.Equal("true", retry.Replayed);
        Assert.Equal(1, a.Count);
    }

    [Fact]
    public async Task ARecordExpiresAfterTheTtl()
    {
        var clock = new FakeTimeProvider();
        await using var a = await StartAsync(o =>
        {
            o.Store = new MemoryStore(clock);
            o.Ttl = TimeSpan.FromSeconds(1);
        });
        await a.SendAsync();
        clock.Advance(TimeSpan.FromMilliseconds(1_001));
        Assert.Null((await a.SendAsync()).Replayed);
        Assert.Equal(2, a.Count);
    }

    [Fact]
    public async Task ALockExpiresAfterTheLockTimeout()
    {
        var clock = new FakeTimeProvider();
        await using var a = await StartAsync(o =>
        {
            o.Store = new MemoryStore(clock);
            o.LockTimeout = TimeSpan.FromSeconds(1);
        });
        a.Delay = 400;
        var slow = a.SendAsync();
        await Task.Delay(100, Ct);
        clock.Advance(TimeSpan.FromMilliseconds(1_001));
        a.Delay = 0;
        var retry = await a.SendAsync();
        Assert.Equal(201, retry.Status);
        Assert.Null(retry.Replayed);
        await slow;
        Assert.Equal(retry.Text, (await a.SendAsync()).Text);
        Assert.Equal(2, a.Count);
    }

    [Fact]
    public async Task AReplayHasTheSavedHeadersAndNeverSetCookie()
    {
        await using var a = await StartAsync(o => o.SaveHeaders = ["X-Total"]);
        a.Headers.AddRange([H("Location", "/orders/41"), H("ETag", "\"v1\""), H("Set-Cookie", "session=abc"), H("X-Request-Id", "r-1"), H("X-Total", "3")]);
        var first = await a.SendAsync();
        Assert.Equal("session=abc", first.Header("Set-Cookie"));
        var retry = await a.SendAsync();
        Assert.Equal("true", retry.Replayed);
        Assert.Equal("/orders/41", retry.Header("Location"));
        Assert.Equal("\"v1\"", retry.Header("ETag"));
        Assert.Equal("3", retry.Header("X-Total"));
        Assert.Equal("application/json", retry.Header("Content-Type"));
        Assert.Null(retry.Header("Set-Cookie"));
        Assert.Null(retry.Header("X-Request-Id"));
    }

    [Fact]
    public async Task AResponseOverMaxResponseBytesReplaysAnEmptyBody()
    {
        await using var a = await StartAsync(o => o.MaxResponseBytes = 10);
        a.Headers.Add(H("Location", "/orders/41"));
        var first = await a.SendAsync();
        Assert.True(first.Text.Length > 10);
        var retry = await a.SendAsync();
        Assert.Equal("true", retry.Replayed);
        Assert.Equal(201, retry.Status);
        Assert.Equal("/orders/41", retry.Header("Location"));
        Assert.Equal("", retry.Text);
    }

    [Fact]
    public async Task ABodyOverMaxBodyBytesHasNoProtection()
    {
        await using var a = await StartAsync(o => o.MaxBodyBytes = 2_048);
        var body = JsonSerializer.Serialize(new { note = new string('x', 3_000) });
        Assert.Null((await a.SendAsync(body: body)).Replayed);
        Assert.Null((await a.SendAsync(body: body)).Replayed);
        Assert.Equal(2, a.Count);
        Assert.Equal([IdempotencyEventType.TooLarge, IdempotencyEventType.TooLarge], a.Events.Select(e => e.Type));
    }

    [Fact]
    public async Task ABodyOverMaxBodyBytesWithNoContentLengthStillReachesTheHandler()
    {
        await using var a = await StartAsync(o => o.MaxBodyBytes = 2_048);
        var body = JsonSerializer.Serialize(new { note = new string('x', 3_000) });
        using var request = new HttpRequestMessage(HttpMethod.Post, "/orders")
        {
            Content = new StreamContent(new UnseekableStream(Encoding.UTF8.GetBytes(body))),
        };
        request.Headers.TryAddWithoutValidation("Idempotency-Key", Key);
        var answer = await Answer.FromAsync(await a.Client.SendAsync(request, Ct));
        Assert.Equal(201, answer.Status);
        Assert.Equal(body, JsonDocument.Parse(answer.Text).RootElement.GetProperty("echo").GetString());
        Assert.Equal(IdempotencyEventType.TooLarge, Assert.Single(a.Events).Type);
    }

    [Fact]
    public async Task TheHandlerGetsTheBodyThatTheMiddlewareHashed()
    {
        await using var a = await StartAsync(map: (app, _) =>
            app.MapPost("/json", (OrderInput order) => Results.Created($"/orders/{order.Qty}", order)));
        var first = await a.SendAsync(path: "/json");
        Assert.Equal(201, first.Status);
        Assert.Equal("{\"sku\":\"TBL-OAK-180\",\"qty\":1}", first.Text);
        Assert.Equal("true", (await a.SendAsync(path: "/json")).Replayed);

        var echo = await a.SendAsync(path: "/echo");
        Assert.Equal(Order, JsonDocument.Parse(echo.Text).RootElement.GetProperty("echo").GetString());
    }

    [Fact]
    public async Task TwoMultipartBodiesWithOtherBoundariesAreTheSameRequest()
    {
        await using var a = await StartAsync(map: (app, test) =>
            app.MapPost("/upload", async (HttpRequest request) =>
            {
                var form = await request.ReadFormAsync(request.HttpContext.RequestAborted);
                var file = form.Files["note"]!;
                using var reader = new StreamReader(file.OpenReadStream());
                return Results.Created("/uploads/1", new { sku = form["sku"].ToString(), note = await reader.ReadToEndAsync() });
            }));
        Task<Answer> Send(string boundary, string qty = "1") =>
            a.SendAsync(path: "/upload", body: Multipart(boundary, qty), contentType: $"multipart/form-data; boundary={boundary}");
        var first = await Send("----FormBoundaryA1b2C3d4");
        Assert.Equal(201, first.Status);
        Assert.Equal("{\"sku\":\"TBL-OAK-180\",\"note\":\"Leave at the door.\"}", first.Text);
        Assert.Equal("true", (await Send("----FormBoundaryZ9y8X7w6")).Replayed);
        Assert.Equal(422, (await Send("----FormBoundaryQ5r6S7t8", "2")).Status);
    }

    [Fact]
    public async Task AUrlEncodedFormReachesTheHandler()
    {
        await using var a = await StartAsync(map: (app, _) =>
            app.MapPost("/form", async (HttpRequest request) =>
                Results.Created("/orders/1", new { sku = (await request.ReadFormAsync(request.HttpContext.RequestAborted))["sku"].ToString() })));
        var first = await a.SendAsync(path: "/form", body: "sku=TBL-OAK-180&qty=1", contentType: "application/x-www-form-urlencoded");
        Assert.Equal("{\"sku\":\"TBL-OAK-180\"}", first.Text);
        Assert.Equal("true", (await a.SendAsync(path: "/form", body: "sku=TBL-OAK-180&qty=1", contentType: "application/x-www-form-urlencoded")).Replayed);
    }

    [Fact]
    public async Task AResponseWrittenToTheBodyWriterIsSavedAndSent()
    {
        await using var a = await StartAsync(map: (app, _) =>
            app.MapPost("/pipe", async context =>
            {
                context.Response.StatusCode = 201;
                context.Response.ContentType = "text/plain";
                await context.Response.BodyWriter.WriteAsync(Encoding.UTF8.GetBytes("written to the pipe"), context.RequestAborted);
            }));
        Assert.Equal("written to the pipe", (await a.SendAsync(path: "/pipe")).Text);
        var retry = await a.SendAsync(path: "/pipe");
        Assert.Equal("true", retry.Replayed);
        Assert.Equal("written to the pipe", retry.Text);
        Assert.Equal("text/plain", retry.Header("Content-Type"));
    }

    [Fact]
    public async Task AReplayOfA204HasNoBody()
    {
        await using var a = await StartAsync(map: (app, _) => app.MapPost("/empty", () => Results.NoContent()));
        await a.SendAsync(path: "/empty");
        var retry = await a.SendAsync(path: "/empty");
        Assert.Equal(204, retry.Status);
        Assert.Equal("true", retry.Replayed);
        Assert.Equal("", retry.Text);
    }

    [Fact]
    public async Task TheAnonymousScopeIsReportedOneTime()
    {
        await using var a = await StartAsync(o => o.Required = new[] { "/a", "/b" });
        await a.SendAsync(path: "/c", key: "cccccccccccccccc");
        Assert.DoesNotContain(a.Events, e => e.Type == IdempotencyEventType.AnonymousScope);
        await a.SendAsync(path: "/a");
        await a.SendAsync(path: "/b");
        var anonymous = Assert.Single(a.Events, e => e.Type == IdempotencyEventType.AnonymousScope);
        Assert.Equal("/a", anonymous.Path);
        Assert.Equal("anonymous-scope", anonymous.Name);
    }

    [Fact]
    public async Task EachEventHasTheMethodThePathTheStoreKeyAndADuration()
    {
        await using var a = await StartAsync();
        await a.SendAsync(method: "PATCH", path: "/orders/41");
        var claimed = a.Events[0];
        Assert.Equal("PATCH", claimed.Method);
        Assert.Equal("/orders/41", claimed.Path);
        Assert.Equal(IdempotencyProtocol.StoreKey("anonymous", "PATCH", "/orders/41", Key), claimed.StoreKey);
        Assert.True(a.Events[1].Duration >= claimed.Duration);
        await a.SendAsync(rawKey: "\"abc\"");
        Assert.Null(a.Events[^1].StoreKey);
        Assert.Equal("invalid-key", a.Events[^1].Name);
    }

    [Fact]
    public async Task TheDefaultOnEventWritesToTheLogger()
    {
        var logs = new CapturingLoggerProvider();
        await using var a = await StartAsync(
            o => o.MaxBodyBytes = 100,
            builder: b =>
            {
                b.Logging.AddProvider(logs);
                b.Logging.SetMinimumLevel(LogLevel.Debug);
            },
            captureEvents: false);
        await a.SendAsync();
        await a.SendAsync(body: new string('x', 200));
        var lines = logs.Lines.Where(l => l.Category.StartsWith("Formwright.Idempotency", StringComparison.Ordinal)).ToList();
        Assert.Contains(lines, l => l.Level == LogLevel.Debug && l.Message.Contains("claimed POST /orders", StringComparison.Ordinal));
        Assert.Contains(lines, l => l.Level == LogLevel.Debug && l.Message.Contains("saved POST /orders", StringComparison.Ordinal));
        Assert.Contains(lines, l => l.Level == LogLevel.Warning && l.Message.Contains("too-large POST /orders", StringComparison.Ordinal));
    }

    [Fact]
    public async Task UseIdempotencyNeedsAddIdempotency()
    {
        var builder = WebApplication.CreateBuilder();
        await using var app = builder.Build();
        var error = Assert.Throws<InvalidOperationException>(() => app.UseIdempotency());
        Assert.Contains("AddIdempotency", error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task AStoreFromTheServicesIsTheDefault()
    {
        var store = new MemoryStore();
        await using var a = await StartAsync(
            o => o.Store = null,
            builder: b => b.Services.AddSingleton<IIdempotencyStore>(store));
        await a.SendAsync();
        Assert.Equal(1, store.Count);
    }

    private static string Multipart(string boundary, string qty) => string.Join("\r\n",
        $"--{boundary}",
        "Content-Disposition: form-data; name=\"sku\"",
        "",
        "TBL-OAK-180",
        $"--{boundary}",
        "Content-Disposition: form-data; name=\"qty\"",
        "",
        qty,
        $"--{boundary}",
        "Content-Disposition: form-data; name=\"note\"; filename=\"note.txt\"",
        "Content-Type: text/plain",
        "",
        "Leave at the door.",
        $"--{boundary}--",
        "");

    public sealed record OrderInput(string Sku, int Qty);

    private sealed class UnseekableStream(byte[] bytes) : MemoryStream(bytes)
    {
        public override bool CanSeek => false;
    }
}
