using System.Diagnostics;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;

namespace Formwright.Idempotency;

/// <summary>The name of an <see cref="IdempotencyEvent"/>.</summary>
public enum IdempotencyEventType
{
    /// <summary>The request claimed its key, and the handler runs.</summary>
    Claimed,

    /// <summary>The record keeps the response of the handler.</summary>
    Saved,

    /// <summary>The record was deleted after the handler, so a retry runs the handler again.</summary>
    Released,

    /// <summary>The middleware sent a saved response.</summary>
    Replayed,

    /// <summary>409: the first request with the key still runs.</summary>
    InProgress,

    /// <summary>422: the key was used with another request.</summary>
    KeyReused,

    /// <summary>400: a required route got no key.</summary>
    MissingKey,

    /// <summary>400: the key is not in the published format.</summary>
    InvalidKey,

    /// <summary>The body is over <c>MaxBodyBytes</c>, so the request has no protection.</summary>
    TooLarge,

    /// <summary>A required route has the anonymous scope. Each engine reports it one time.</summary>
    AnonymousScope,
}

/// <summary>What the middleware did with one request. <c>OnEvent</c> gets it.</summary>
/// <param name="Type">What happened.</param>
/// <param name="Method">The request method.</param>
/// <param name="Path">The request path.</param>
/// <param name="StoreKey">The hashed store key, when the request had a valid key and a body under the limit.</param>
/// <param name="Duration">The time from the start of the request in the middleware.</param>
public sealed record IdempotencyEvent(IdempotencyEventType Type, string Method, string Path, string? StoreKey, TimeSpan Duration)
{
    /// <summary>The protocol name of the event, for example <c>in-progress</c>.</summary>
    public string Name => Type switch
    {
        IdempotencyEventType.Claimed => "claimed",
        IdempotencyEventType.Saved => "saved",
        IdempotencyEventType.Released => "released",
        IdempotencyEventType.Replayed => "replayed",
        IdempotencyEventType.InProgress => "in-progress",
        IdempotencyEventType.KeyReused => "key-reused",
        IdempotencyEventType.MissingKey => "missing-key",
        IdempotencyEventType.InvalidKey => "invalid-key",
        IdempotencyEventType.TooLarge => "too-large",
        IdempotencyEventType.AnonymousScope => "anonymous-scope",
        _ => Type.ToString(),
    };
}

/// <summary>
/// Which requests must have a key: <see cref="None"/> (the default), <see cref="All"/>, a list of
/// paths, or a function. A <c>bool</c> and a <c>string[]</c> convert to it:
/// <c>options.Required = true</c>, <c>options.Required = new[] { "/payments" }</c>.
/// </summary>
public sealed class KeyRequirement
{
    /// <summary>No route requires a key.</summary>
    public static readonly KeyRequirement None = new((_, _) => false);

    /// <summary>Each route requires a key.</summary>
    public static readonly KeyRequirement All = new((_, _) => true);

    private readonly Func<string, string, bool> _required;

    private KeyRequirement(Func<string, string, bool> required) => _required = required;

    /// <summary>The routes with one of these paths, as received.</summary>
    /// <param name="paths">The paths.</param>
    /// <returns>The requirement.</returns>
    public static KeyRequirement Paths(params string[] paths)
    {
        var set = new HashSet<string>(paths, StringComparer.Ordinal);
        return new((path, _) => set.Contains(path));
    }

    /// <summary>The requests for which a function gives <c>true</c>.</summary>
    /// <param name="required">Gets the path and the method in upper case.</param>
    /// <returns>The requirement.</returns>
    public static KeyRequirement When(Func<string, string, bool> required)
    {
        ArgumentNullException.ThrowIfNull(required);
        return new(required);
    }

    /// <summary>Whether a request needs a key.</summary>
    /// <param name="path">The path as received.</param>
    /// <param name="method">The method in upper case.</param>
    /// <returns><c>true</c> when a request with no key gets 400 missing-key.</returns>
    public bool IsRequired(string path, string method) => _required(path, method);

    /// <summary><see cref="All"/> for <c>true</c>, <see cref="None"/> for <c>false</c>.</summary>
    /// <param name="all">Each route or no route.</param>
    public static implicit operator KeyRequirement(bool all) => all ? All : None;

    /// <summary>The routes with one of these paths.</summary>
    /// <param name="paths">The paths.</param>
    public static implicit operator KeyRequirement(string[] paths) => Paths(paths);
}

/// <summary>The options that each middleware shares. The names and the defaults are the same in each language.</summary>
public class IdempotencyEngineOptions
{
    /// <summary>The place that keeps the records. The middleware takes the <see cref="IIdempotencyStore"/> of the services when it is null.</summary>
    public IIdempotencyStore? Store { get; set; }

    /// <summary>The methods to protect. The default is POST and PATCH.</summary>
    public IList<string> Methods { get; set; } = new List<string>(IdempotencyDefaults.Methods);

    /// <summary>Refuse a request with no key: <c>true</c> for each route, a list of paths, or a function. The default is <c>false</c>.</summary>
    public KeyRequirement Required { get; set; } = KeyRequirement.None;

    /// <summary>How long a completed record stays. The default is 24 hours.</summary>
    public TimeSpan Ttl { get; set; } = IdempotencyDefaults.Ttl;

    /// <summary>How long an in-flight record stays. The default is 60 seconds.</summary>
    public TimeSpan LockTimeout { get; set; } = IdempotencyDefaults.LockTimeout;

    /// <summary>Save a 5xx response too. The default is <c>false</c>.</summary>
    public bool SaveServerErrors { get; set; }

    /// <summary>A bigger request body passes with no protection. The default is 10 MiB.</summary>
    public long MaxBodyBytes { get; set; } = IdempotencyDefaults.MaxBodyBytes;

    /// <summary>A bigger response is replayed with an empty body. The default is 1 MiB.</summary>
    public long MaxResponseBytes { get; set; } = IdempotencyDefaults.MaxResponseBytes;

    /// <summary>More response headers to keep.</summary>
    public IList<string> SaveHeaders { get; set; } = new List<string>();

    /// <summary>
    /// Gets each event. The default writes a Debug line to the logger for each event, and a
    /// Warning for <c>too-large</c> and <c>anonymous-scope</c>.
    /// </summary>
    public Action<IdempotencyEvent>? OnEvent { get; set; }
}

/// <summary>One request, as a middleware gives it to the engine.</summary>
public sealed class EngineRequest
{
    /// <summary>The request method.</summary>
    public required string Method { get; init; }

    /// <summary>The path as received, with no query string.</summary>
    public required string Path { get; init; }

    /// <summary>The path and the query string as received.</summary>
    public required string Target { get; init; }

    /// <summary>The value of the Idempotency-Key header, or null.</summary>
    public string? Key { get; init; }

    /// <summary>The value of the Content-Type header.</summary>
    public string? ContentType { get; init; }

    /// <summary>The value of the Content-Length header, when the request has one.</summary>
    public long? ContentLength { get; init; }

    /// <summary>The endpoint requires a key (<c>RequireIdempotency()</c> or <c>[Idempotent]</c>).</summary>
    public bool EndpointRequiresKey { get; init; }

    /// <summary>The scope of the request. The engine calls it only for a protected request.</summary>
    public required Func<string> Scope { get; init; }

    /// <summary>
    /// Reads the body, up to a limit. It gives <c>null</c> for a bigger body, and the handler
    /// still gets the full body. The engine calls it only for a protected request, and one time.
    /// </summary>
    public required Func<long, CancellationToken, ValueTask<byte[]?>> ReadBody { get; init; }
}

/// <summary>A claimed request. Give it to <see cref="IdempotencyEngine.FinishAsync"/> or <see cref="IdempotencyEngine.AbortAsync"/>.</summary>
/// <param name="StoreKey">The hashed key of the record.</param>
/// <param name="Token">The token of the claim.</param>
/// <param name="Method">The request method.</param>
/// <param name="Path">The request path.</param>
/// <param name="Started">When the engine got the request, from <see cref="Stopwatch.GetTimestamp"/>.</param>
public sealed record Ticket(string StoreKey, string Token, string Method, string Path, long Started);

/// <summary>The result of <see cref="IdempotencyEngine.BeginAsync"/>.</summary>
public abstract record Begin
{
    private Begin()
    {
    }

    /// <summary>Run the handler with no protection.</summary>
    public sealed record Pass : Begin
    {
        /// <summary>The one value.</summary>
        public static readonly Pass Instance = new();
    }

    /// <summary>Write this response, and do not run the handler: a replay or a problem.</summary>
    /// <param name="Response">The response.</param>
    public sealed record Respond(SavedResponse Response) : Begin;

    /// <summary>Run the handler, then call <c>FinishAsync</c> with its response, or <c>AbortAsync</c> on an exception.</summary>
    /// <param name="Ticket">The claim.</param>
    public sealed record Proceed(Ticket Ticket) : Begin;
}

/// <summary>
/// The protocol in one class, with no framework. A middleware calls <see cref="BeginAsync"/>
/// before the handler, then <see cref="FinishAsync"/> or <see cref="AbortAsync"/>.
/// </summary>
public sealed class IdempotencyEngine
{
    private static readonly Action<ILogger, string, string, string, string?, double, string, Exception?> LogDebug =
        LoggerMessage.Define<string, string, string, string?, double, string>(
            LogLevel.Debug, new EventId(1, "IdempotencyEvent"), "Idempotency {Event} {Method} {Path} (store key {StoreKey}, {Duration} ms){Advice}");

    private static readonly Action<ILogger, string, string, string, string?, double, string, Exception?> LogWarning =
        LoggerMessage.Define<string, string, string, string?, double, string>(
            LogLevel.Warning, new EventId(2, "IdempotencyWarning"), "Idempotency {Event} {Method} {Path} (store key {StoreKey}, {Duration} ms){Advice}");

    private readonly IIdempotencyStore _store;
    private readonly HashSet<string> _methods;
    private readonly KeyRequirement _required;
    private readonly TimeSpan _ttl;
    private readonly TimeSpan _lockTimeout;
    private readonly bool _saveServerErrors;
    private readonly long _maxBodyBytes;
    private readonly long _maxResponseBytes;
    private readonly string[] _saveHeaders;
    private readonly Action<IdempotencyEvent> _onEvent;
    private int _anonymousReported;

    /// <summary>An engine.</summary>
    /// <param name="options">The store and the options.</param>
    /// <param name="logger">The logger of the default <c>OnEvent</c>. With none, the default writes nothing.</param>
    public IdempotencyEngine(IdempotencyEngineOptions options, ILogger? logger = null)
        : this(
            options,
            (options ?? throw new ArgumentNullException(nameof(options))).Store
                ?? throw new ArgumentException("The Store option is required.", nameof(options)),
            logger)
    {
    }

    /// <summary>An engine with a store from another place, for example the services of an app.</summary>
    /// <param name="options">The options. The engine ignores their <c>Store</c>.</param>
    /// <param name="store">The store.</param>
    /// <param name="logger">The logger of the default <c>OnEvent</c>.</param>
    public IdempotencyEngine(IdempotencyEngineOptions options, IIdempotencyStore store, ILogger? logger = null)
    {
        ArgumentNullException.ThrowIfNull(options);
        ArgumentNullException.ThrowIfNull(store);
        _store = store;
        _methods = new HashSet<string>(options.Methods.Select(m => m.ToUpperInvariant()), StringComparer.OrdinalIgnoreCase);
        _required = options.Required ?? KeyRequirement.None;
        _ttl = options.Ttl;
        _lockTimeout = options.LockTimeout;
        _saveServerErrors = options.SaveServerErrors;
        _maxBodyBytes = options.MaxBodyBytes;
        _maxResponseBytes = options.MaxResponseBytes;
        _saveHeaders = options.SaveHeaders.ToArray();
        _onEvent = options.OnEvent ?? Log(logger ?? NullLogger.Instance);
    }

    /// <summary>Whether the engine protects a method.</summary>
    /// <param name="method">The method, in any case.</param>
    /// <returns><c>true</c> for a method in <c>Methods</c>.</returns>
    public bool Protects(string method) => _methods.Contains(method);

    /// <summary>Decides what happens to a request before the handler.</summary>
    /// <param name="request">The request, from the middleware.</param>
    /// <param name="cancellationToken">Cancels the store call.</param>
    /// <returns>Pass, Respond with a response, or Proceed with a ticket.</returns>
    public async Task<Begin> BeginAsync(EngineRequest request, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(request);
        var call = new Call(this, request, request.Method.ToUpperInvariant(), Stopwatch.GetTimestamp());

        if (!_methods.Contains(call.Method)) return Begin.Pass.Instance;
        var parsed = IdempotencyProtocol.ParseKey(request.Key);
        if (parsed.Result != KeyResultKind.Valid) return WithNoValidKey(call, parsed.Result);

        var body = await ReadBodyAsync(request, cancellationToken).ConfigureAwait(false);
        if (body is null)
        {
            call.Emit(IdempotencyEventType.TooLarge);
            return Begin.Pass.Instance;
        }

        var scope = request.Scope();
        var key = IdempotencyProtocol.StoreKey(scope, call.Method, request.Path, parsed.Key!);
        if (scope == "anonymous") ReportAnonymousScope(call, key);
        var print = IdempotencyProtocol.Fingerprint(call.Method, request.Target, request.ContentType, body);
        var claim = await _store.ClaimAsync(key, print, _lockTimeout, cancellationToken).ConfigureAwait(false);
        return Decide(call, key, print, claim);
    }

    /// <summary>Saves or releases the record after the handler, by the status of its response.</summary>
    /// <param name="ticket">The ticket from <see cref="BeginAsync"/>.</param>
    /// <param name="response">The status, the headers and the full body of the handler response.</param>
    /// <param name="cancellationToken">Cancels the store call.</param>
    public async Task FinishAsync(Ticket ticket, SavedResponse response, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(ticket);
        ArgumentNullException.ThrowIfNull(response);
        if (IdempotencyProtocol.SaveDecision(response.Status, _saveServerErrors) == RecordDecision.Release)
        {
            await AbortAsync(ticket, cancellationToken).ConfigureAwait(false);
            return;
        }
        var body = IdempotencyProtocol.FitsResponseLimit(response.Body.LongLength, _maxResponseBytes) ? response.Body : [];
        var saved = new SavedResponse(response.Status, IdempotencyProtocol.SavedHeaders(response.Headers, _saveHeaders), body);
        await _store.CompleteAsync(ticket.StoreKey, ticket.Token, saved, _ttl, cancellationToken).ConfigureAwait(false);
        Emit(IdempotencyEventType.Saved, ticket);
    }

    /// <summary>Releases the record after an exception in the handler, so that a retry runs it again.</summary>
    /// <param name="ticket">The ticket from <see cref="BeginAsync"/>.</param>
    /// <param name="cancellationToken">Cancels the store call.</param>
    public async Task AbortAsync(Ticket ticket, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(ticket);
        await _store.ReleaseAsync(ticket.StoreKey, ticket.Token, cancellationToken).ConfigureAwait(false);
        Emit(IdempotencyEventType.Released, ticket);
    }

    /// <summary>A saved response with the replay header.</summary>
    /// <param name="saved">The response from the store.</param>
    /// <returns>The response to write.</returns>
    public SavedResponse Replay(SavedResponse saved)
    {
        ArgumentNullException.ThrowIfNull(saved);
        var replayed = IdempotencyProtocol.ReplayedHeader;
        return saved with { Headers = [.. saved.Headers, new(replayed.Key.ToLowerInvariant(), replayed.Value)] };
    }

    /// <summary>A request with no key passes, except on a required route. An invalid key is refused on each route.</summary>
    private static Begin WithNoValidKey(Call call, KeyResultKind result)
    {
        if (result == KeyResultKind.Invalid) return call.Refuse(ProblemName.InvalidKey, IdempotencyEventType.InvalidKey);
        return call.RequiresKey() ? call.Refuse(ProblemName.MissingKey, IdempotencyEventType.MissingKey) : Begin.Pass.Instance;
    }

    /// <summary>The body, or null when it is over the limit. A Content-Length over the limit reads nothing.</summary>
    private async ValueTask<byte[]?> ReadBodyAsync(EngineRequest request, CancellationToken cancellationToken)
    {
        if ((request.ContentLength ?? 0) > _maxBodyBytes) return null;
        return await request.ReadBody(_maxBodyBytes, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Reports the first required route with the anonymous scope.</summary>
    private void ReportAnonymousScope(Call call, string key)
    {
        if (Volatile.Read(ref _anonymousReported) == 0 && call.RequiresKey()
            && Interlocked.Exchange(ref _anonymousReported, 1) == 0)
        {
            call.Emit(IdempotencyEventType.AnonymousScope, key);
        }
    }

    /// <summary>What the claim of the store means for the request.</summary>
    private Begin Decide(Call call, string key, string print, ClaimResult claim)
    {
        switch (claim)
        {
            case ClaimResult.Claimed claimed:
                call.Emit(IdempotencyEventType.Claimed, key);
                return new Begin.Proceed(new Ticket(key, claimed.Token, call.Method, call.Request.Path, call.Started));
            case ClaimResult.InFlight inFlight when inFlight.Fingerprint != print:
            case ClaimResult.Completed completed when completed.Fingerprint != print:
                return call.Refuse(ProblemName.KeyReused, IdempotencyEventType.KeyReused, key);
            case ClaimResult.InFlight:
                return call.Refuse(ProblemName.InProgress, IdempotencyEventType.InProgress, key);
            case ClaimResult.Completed completed:
                call.Emit(IdempotencyEventType.Replayed, key);
                return new Begin.Respond(Replay(completed.Response));
            default:
                throw new InvalidOperationException($"The store gave an unknown claim result: {claim}.");
        }
    }

    private void Emit(IdempotencyEventType type, Ticket ticket) =>
        _onEvent(new IdempotencyEvent(type, ticket.Method, ticket.Path, ticket.StoreKey, Stopwatch.GetElapsedTime(ticket.Started)));

    private static Action<IdempotencyEvent> Log(ILogger logger) => e =>
    {
        var warning = e.Type is IdempotencyEventType.TooLarge or IdempotencyEventType.AnonymousScope;
        if (!logger.IsEnabled(warning ? LogLevel.Warning : LogLevel.Debug)) return;
        var advice = e.Type switch
        {
            IdempotencyEventType.TooLarge => ": the body is over MaxBodyBytes, so the request has no protection.",
            IdempotencyEventType.AnonymousScope =>
                ": a required route has the anonymous scope, so all anonymous clients share its keys. Set the Scope option.",
            _ => "",
        };
        (warning ? LogWarning : LogDebug)(logger, e.Name, e.Method, e.Path, e.StoreKey, e.Duration.TotalMilliseconds, advice, null);
    };

    /// <summary>One request in <see cref="BeginAsync"/>, with its method in upper case and its start.</summary>
    private readonly record struct Call(IdempotencyEngine Engine, EngineRequest Request, string Method, long Started)
    {
        /// <summary>Whether the endpoint or the <c>Required</c> option requires a key.</summary>
        public bool RequiresKey() => Request.EndpointRequiresKey || Engine._required.IsRequired(Request.Path, Method);

        public void Emit(IdempotencyEventType type, string? key = null) =>
            Engine._onEvent(new IdempotencyEvent(type, Method, Request.Path, key, Stopwatch.GetElapsedTime(Started)));

        /// <summary>Reports the event, and answers with the problem.</summary>
        public Begin Refuse(ProblemName name, IdempotencyEventType type, string? key = null)
        {
            Emit(type, key);
            return new Begin.Respond(IdempotencyProtocol.ProblemResponse(name));
        }
    }
}
