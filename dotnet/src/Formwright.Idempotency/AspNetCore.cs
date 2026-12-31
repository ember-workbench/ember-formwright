using System.Buffers;
using System.Security.Claims;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Features;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;

namespace Formwright.Idempotency;

/// <summary>The options of the ASP.NET Core middleware: the options of the engine, and the scope.</summary>
public sealed class IdempotencyOptions : IdempotencyEngineOptions
{
    /// <summary>
    /// The principal of a request, for example the id of the user. With no function, the
    /// principal is the <see cref="ClaimTypes.NameIdentifier"/> claim of <c>HttpContext.User</c>.
    /// With no principal, the scope is a hash of the Authorization header, else <c>anonymous</c>.
    /// </summary>
    public Func<HttpContext, string?>? Scope { get; set; }
}

/// <summary>Endpoint metadata that requires an idempotency key.</summary>
public interface IIdempotencyMetadata
{
    /// <summary>When <c>true</c>, a request with no key gets 400 missing-key.</summary>
    bool Required { get; }
}

/// <summary>
/// Requires an idempotency key on a controller, an action or a minimal API handler. The
/// <c>Methods</c> option still decides which methods the middleware protects.
/// </summary>
[AttributeUsage(AttributeTargets.Class | AttributeTargets.Method | AttributeTargets.Delegate, Inherited = true, AllowMultiple = false)]
public sealed class IdempotentAttribute : Attribute, IIdempotencyMetadata
{
    /// <inheritdoc />
    public bool Required => true;
}

/// <summary>
/// The middleware. It reads the body of a protected request, claims its key, runs the rest of
/// the pipeline with the response in a buffer, saves or releases the record, then sends the
/// response. Add it with <see cref="IdempotencyApplicationBuilderExtensions.UseIdempotency"/>.
/// </summary>
public sealed class IdempotencyMiddleware
{
    private static readonly HashSet<int> NoBody = [101, 103, 204, 205, 304];
    private static readonly TimeSpan RecordCleanupTimeout = TimeSpan.FromSeconds(5);

    private readonly RequestDelegate _next;
    private readonly IdempotencyEngine _engine;
    private readonly Func<HttpContext, string?> _principal;

    /// <summary>The middleware.</summary>
    /// <param name="next">The rest of the pipeline.</param>
    /// <param name="engine">The engine from <c>AddIdempotency</c>.</param>
    /// <param name="options">The options from <c>AddIdempotency</c>.</param>
    public IdempotencyMiddleware(RequestDelegate next, IdempotencyEngine engine, IOptions<IdempotencyOptions> options)
    {
        ArgumentNullException.ThrowIfNull(next);
        ArgumentNullException.ThrowIfNull(engine);
        ArgumentNullException.ThrowIfNull(options);
        _next = next;
        _engine = engine;
        _principal = options.Value.Scope ?? (context => context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value);
    }

    /// <summary>Runs one request.</summary>
    /// <param name="context">The request.</param>
    /// <returns>A task that completes when the response is sent.</returns>
    public async Task InvokeAsync(HttpContext context)
    {
        ArgumentNullException.ThrowIfNull(context);
        if (!_engine.Protects(context.Request.Method))
        {
            await _next(context).ConfigureAwait(false);
            return;
        }

        var request = context.Request;
        var originalBody = request.Body;
        try
        {
            var (path, target) = TargetOf(context);
            var begin = await _engine.BeginAsync(
                new EngineRequest
                {
                    Method = request.Method,
                    Path = path,
                    Target = target,
                    Key = Joined(request.Headers[IdempotencyProtocol.IdempotencyHeader]),
                    ContentType = request.ContentType,
                    ContentLength = request.ContentLength,
                    EndpointRequiresKey = context.GetEndpoint()?.Metadata.GetMetadata<IIdempotencyMetadata>()?.Required == true,
                    Scope = () => IdempotencyProtocol.DefaultScope(_principal(context), Joined(request.Headers.Authorization)),
                    ReadBody = (limit, ct) => ReadBodyAsync(request, limit, ct),
                },
                context.RequestAborted).ConfigureAwait(false);

            switch (begin)
            {
                case Begin.Respond respond:
                    await WriteAsync(context, respond.Response).ConfigureAwait(false);
                    return;
                case Begin.Proceed proceed:
                    await ProceedAsync(context, proceed.Ticket).ConfigureAwait(false);
                    return;
                default:
                    await _next(context).ConfigureAwait(false);
                    return;
            }
        }
        finally
        {
            request.Body = originalBody;
        }
    }

    private async Task ProceedAsync(HttpContext context, Ticket ticket)
    {
        var original = context.Features.Get<IHttpResponseBodyFeature>()
            ?? throw new InvalidOperationException("The server has no IHttpResponseBodyFeature.");
        using var buffer = new MemoryStream();
        var capture = new StreamResponseBodyFeature(buffer, original);
        context.Features.Set<IHttpResponseBodyFeature>(capture);
        try
        {
            await _next(context).ConfigureAwait(false);
            await capture.CompleteAsync().ConfigureAwait(false);
        }
        catch
        {
            context.Features.Set(original);
            // Settle the record even when the client went away, so that a retry is not refused.
            using var cleanup = new CancellationTokenSource(RecordCleanupTimeout);
            await _engine.AbortAsync(ticket, cleanup.Token).ConfigureAwait(false);
            throw;
        }
        context.Features.Set(original);

        var response = context.Response;
        var body = buffer.ToArray();
        var saved = new SavedResponse(response.StatusCode, HeadersOf(response.Headers), body);
        using (var cleanup = new CancellationTokenSource(RecordCleanupTimeout))
        {
            await _engine.FinishAsync(ticket, saved, cleanup.Token).ConfigureAwait(false);
        }
        if (NoBody.Contains(response.StatusCode) || HttpMethods.IsHead(context.Request.Method)) return;
        response.ContentLength ??= body.LongLength;
        if (body.Length > 0) await response.Body.WriteAsync(body, context.RequestAborted).ConfigureAwait(false);
    }

    private static async Task WriteAsync(HttpContext context, SavedResponse saved)
    {
        var response = context.Response;
        response.StatusCode = saved.Status;
        foreach (var (name, value) in saved.Headers) response.Headers.Append(name, value);
        if (NoBody.Contains(saved.Status) || HttpMethods.IsHead(context.Request.Method)) return;
        response.ContentLength = saved.Body.LongLength;
        if (saved.Body.Length > 0) await response.Body.WriteAsync(saved.Body, context.RequestAborted).ConfigureAwait(false);
    }

    /// <summary>The path and the target as received: the raw request target when the server gives it.</summary>
    private static (string Path, string Target) TargetOf(HttpContext context)
    {
        var raw = context.Features.Get<IHttpRequestFeature>()?.RawTarget;
        if (!string.IsNullOrEmpty(raw) && raw[0] == '/')
        {
            var query = raw.IndexOf('?', StringComparison.Ordinal);
            return (query < 0 ? raw : raw[..query], raw);
        }
        var request = context.Request;
        var path = request.PathBase.Add(request.Path).ToUriComponent();
        return (path, path + request.QueryString.ToUriComponent());
    }

    private static string? Joined(Microsoft.Extensions.Primitives.StringValues values) =>
        values.Count switch
        {
            0 => null,
            1 => values[0],
            _ => string.Join(", ", values.ToArray()),
        };

    private static List<KeyValuePair<string, string>> HeadersOf(IHeaderDictionary headers)
    {
        var list = new List<KeyValuePair<string, string>>();
        foreach (var (name, values) in headers)
        {
            foreach (var value in values)
                if (value is not null) list.Add(new(name, value));
        }
        return list;
    }

    /// <summary>
    /// Reads the body up to the limit, and gives the handler the same bytes. Over the limit, the
    /// handler gets the bytes read so far and then the rest of the stream.
    /// </summary>
    private static async ValueTask<byte[]?> ReadBodyAsync(HttpRequest request, long limit, CancellationToken cancellationToken)
    {
        var source = request.Body;
        if (request.ContentLength is { } length && length <= limit)
        {
            if (length == 0) return [];
            var bytes = new byte[length];
            var count = await source.ReadAtLeastAsync(bytes, bytes.Length, throwOnEndOfStream: false, cancellationToken).ConfigureAwait(false);
            if (count < bytes.Length) Array.Resize(ref bytes, count);
            request.Body = new MemoryStream(bytes, writable: false);
            return bytes;
        }

        using var buffer = new MemoryStream();
        var chunk = ArrayPool<byte>.Shared.Rent(81_920);
        try
        {
            while (buffer.Length <= limit)
            {
                var max = (int)Math.Min(chunk.Length, limit + 1 - buffer.Length);
                var read = await source.ReadAsync(chunk.AsMemory(0, max), cancellationToken).ConfigureAwait(false);
                if (read == 0) break;
                buffer.Write(chunk, 0, read);
            }
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(chunk);
        }
        var body = buffer.ToArray();
        if (body.LongLength > limit)
        {
            request.Body = new PrefixedStream(body, source);
            return null;
        }
        request.Body = new MemoryStream(body, writable: false);
        return body;
    }

    /// <summary>A read-only stream: some bytes that the middleware read, then the rest of the request body.</summary>
    private sealed class PrefixedStream(byte[] prefix, Stream rest) : Stream
    {
        private int _offset;

        public override bool CanRead => true;

        public override bool CanSeek => false;

        public override bool CanWrite => false;

        public override long Length => throw new NotSupportedException();

        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

        public override int Read(Span<byte> buffer)
        {
            if (_offset < prefix.Length) return Take(buffer);
            return rest.Read(buffer);
        }

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
            ReadAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            if (_offset < prefix.Length) return ValueTask.FromResult(Take(buffer.Span));
            return rest.ReadAsync(buffer, cancellationToken);
        }

        public override void Flush()
        {
        }

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

        public override void SetLength(long value) => throw new NotSupportedException();

        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        private int Take(Span<byte> buffer)
        {
            var count = Math.Min(buffer.Length, prefix.Length - _offset);
            prefix.AsSpan(_offset, count).CopyTo(buffer);
            _offset += count;
            return count;
        }
    }
}

/// <summary>Adds idempotency to the services of an app.</summary>
public static class IdempotencyServiceCollectionExtensions
{
    /// <summary>
    /// Adds the engine and its options. The store is <c>options.Store</c>, else the
    /// <see cref="IIdempotencyStore"/> of the services.
    /// </summary>
    /// <param name="services">The services.</param>
    /// <param name="configure">Sets the options.</param>
    /// <returns>The services.</returns>
    public static IServiceCollection AddIdempotency(this IServiceCollection services, Action<IdempotencyOptions>? configure = null)
    {
        ArgumentNullException.ThrowIfNull(services);
        services.AddOptions<IdempotencyOptions>();
        if (configure is not null) services.Configure(configure);
        services.TryAddSingleton(provider =>
        {
            var options = provider.GetRequiredService<IOptions<IdempotencyOptions>>().Value;
            var store = options.Store ?? provider.GetService<IIdempotencyStore>()
                ?? throw new InvalidOperationException(
                    "AddIdempotency needs a store. Set options.Store, or add an IIdempotencyStore to the services, "
                    + "for example services.AddSingleton<IIdempotencyStore, MemoryStore>().");
            return new IdempotencyEngine(options, store, provider.GetService<ILogger<IdempotencyEngine>>());
        });
        return services;
    }
}

/// <summary>Adds the middleware to the pipeline of an app.</summary>
public static class IdempotencyApplicationBuilderExtensions
{
    /// <summary>
    /// Adds the middleware. Call it after <c>UseRouting</c> (a <c>WebApplication</c> adds it) and
    /// after <c>UseAuthentication</c>, so that the middleware sees the endpoint and the user.
    /// </summary>
    /// <param name="app">The app.</param>
    /// <returns>The app.</returns>
    public static IApplicationBuilder UseIdempotency(this IApplicationBuilder app)
    {
        ArgumentNullException.ThrowIfNull(app);
        if (app.ApplicationServices.GetService<IdempotencyEngine>() is null)
            throw new InvalidOperationException("UseIdempotency needs the services of AddIdempotency. Call builder.Services.AddIdempotency(...) first.");
        return app.UseMiddleware<IdempotencyMiddleware>();
    }
}

/// <summary>Requires an idempotency key on an endpoint.</summary>
public static class IdempotencyEndpointConventionBuilderExtensions
{
    /// <summary>A request to the endpoint with no key gets 400 missing-key.</summary>
    /// <typeparam name="TBuilder">The builder of the endpoint.</typeparam>
    /// <param name="builder">The builder.</param>
    /// <returns>The builder.</returns>
    public static TBuilder RequireIdempotency<TBuilder>(this TBuilder builder)
        where TBuilder : IEndpointConventionBuilder
    {
        ArgumentNullException.ThrowIfNull(builder);
        return builder.WithMetadata(new IdempotentAttribute());
    }
}
