package com.joegaudet.formwright.idempotency;

import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;

/**
 * The protocol in one class, with no framework. An adapter calls {@link #begin} before the
 * handler, then {@link #finish} or {@link #abort}. The servlet filter of the Spring Boot starter is
 * such an adapter. An engine is safe for use by many threads.
 */
public final class IdempotencyEngine {

  private static final System.Logger LOGGER = System.getLogger(IdempotencyEngine.class.getPackageName());
  private static final Begin PASS = new Begin.Pass();

  /** The fields of each event of a request. The store key is {@code null} until the engine knows it. */
  private record Trace(String method, String path, String storeKey, long startedNanos) {

    static Trace of(Ticket ticket) {
      return new Trace(ticket.method(), ticket.path(), ticket.storeKey(), ticket.startedNanos());
    }
  }

  private final EngineOptions options;
  private final Set<String> methods;
  private final AtomicBoolean anonymousReported = new AtomicBoolean();

  /**
   * An engine with its options.
   *
   * @param options the store and the options
   */
  public IdempotencyEngine(EngineOptions options) {
    this.options = options;
    this.methods = Set.copyOf(options.methods());
  }

  /**
   * The options of the engine.
   *
   * @return the options
   */
  public EngineOptions options() {
    return options;
  }

  /**
   * Whether the engine protects a method.
   *
   * @param method the request method, in any case
   * @return {@code true} for a method in {@code methods}
   */
  public boolean protects(String method) {
    return methods.contains(method.toUpperCase(Locale.ROOT));
  }

  /**
   * Decides what happens to a request before the handler (steps 1 to 6 of the protocol).
   *
   * @param request the request, from the adapter
   * @return {@code Pass}, {@code Respond} with a response, or {@code Proceed} with a ticket
   * @throws IOException when the read of the body fails
   */
  public Begin begin(EngineRequest request) throws IOException {
    long started = System.nanoTime();
    String method = request.method().toUpperCase(Locale.ROOT);
    if (!methods.contains(method)) {
      return PASS;
    }
    Trace trace = new Trace(method, request.path(), null, started);
    KeyResult parsed = IdempotencyKey.parse(request.key());
    if (!parsed.isValid()) {
      return withNoKey(request, parsed, trace);
    }
    Optional<byte[]> body = readBody(request);
    if (body.isEmpty()) {
      emit(IdempotencyEvent.Type.TOO_LARGE, trace);
      return PASS;
    }
    return claim(request, parsed.key(), body.get(), trace);
  }

  private Begin withNoKey(EngineRequest request, KeyResult parsed, Trace trace) {
    if (!parsed.isMissing()) {
      return problem(Problem.INVALID_KEY, trace);
    }
    return isRequired(request, trace) ? problem(Problem.MISSING_KEY, trace) : PASS;
  }

  /** The body, or empty when it is over the limit. */
  private Optional<byte[]> readBody(EngineRequest request) throws IOException {
    if (request.contentLength() > options.maxBodyBytes()) {
      return Optional.empty();
    }
    byte[] body = request.body().read();
    return body.length > options.maxBodyBytes() ? Optional.empty() : Optional.of(body);
  }

  private Begin claim(EngineRequest request, String key, byte[] body, Trace keyless) {
    String scope = request.scope().get();
    String storeKey = Scopes.storeKey(scope, keyless.method(), keyless.path(), key);
    Trace trace = new Trace(keyless.method(), keyless.path(), storeKey, keyless.startedNanos());
    if (Scopes.ANONYMOUS.equals(scope)) {
      reportAnonymousScope(request, trace);
    }
    String print = Fingerprint.of(trace.method(), request.target(), request.contentType(), body);
    return switch (options.store().claim(storeKey, print, options.lockTimeout())) {
      case Claim.Claimed claimed -> proceed(claimed, trace);
      case Claim.InFlight inFlight ->
          problem(inFlight.fingerprint().equals(print) ? Problem.IN_PROGRESS : Problem.KEY_REUSED, trace);
      case Claim.Completed completed -> respondAgain(completed, print, trace);
    };
  }

  /** Reports one time that a required route has the anonymous scope. */
  private void reportAnonymousScope(EngineRequest request, Trace trace) {
    if (!anonymousReported.get() && isRequired(request, trace) && anonymousReported.compareAndSet(false, true)) {
      emit(IdempotencyEvent.Type.ANONYMOUS_SCOPE, trace);
    }
  }

  private Begin proceed(Claim.Claimed claimed, Trace trace) {
    emit(IdempotencyEvent.Type.CLAIMED, trace);
    return new Begin.Proceed(
        new Ticket(trace.storeKey(), claimed.token(), trace.method(), trace.path(), trace.startedNanos()));
  }

  private Begin respondAgain(Claim.Completed completed, String print, Trace trace) {
    if (!completed.fingerprint().equals(print)) {
      return problem(Problem.KEY_REUSED, trace);
    }
    emit(IdempotencyEvent.Type.REPLAYED, trace);
    return new Begin.Respond(replay(completed.response()));
  }

  /**
   * Saves or releases the record after the handler, by the status of its response (step 7).
   *
   * @param ticket the ticket from {@link #begin}
   * @param response the status, the headers and the full body of the handler response
   */
  public void finish(Ticket ticket, SavedResponse response) {
    if (ResponseRules.saveDecision(response.status(), options.saveServerErrors()) == SaveDecision.RELEASE) {
      abort(ticket);
      return;
    }
    byte[] body = ResponseRules.fitsResponseLimit(response.bodyLength(), options.maxResponseBytes())
        ? response.body()
        : new byte[0];
    SavedResponse saved = new SavedResponse(response.status(),
        ResponseRules.savedHeaders(response.headers(), options.saveHeaders()), body);
    options.store().complete(ticket.storeKey(), ticket.token(), saved, options.ttl());
    emit(IdempotencyEvent.Type.SAVED, Trace.of(ticket));
  }

  /**
   * Releases the record after an exception in the handler, so that a retry runs it again.
   *
   * @param ticket the ticket from {@link #begin}
   */
  public void abort(Ticket ticket) {
    options.store().release(ticket.storeKey(), ticket.token());
    emit(IdempotencyEvent.Type.RELEASED, Trace.of(ticket));
  }

  /**
   * A saved response with the replay header.
   *
   * @param saved the response from the store
   * @return the response to write
   */
  public SavedResponse replay(SavedResponse saved) {
    List<Header> headers = new ArrayList<>(saved.headers());
    headers.add(new Header(ResponseRules.REPLAYED_HEADER.name().toLowerCase(Locale.ROOT),
        ResponseRules.REPLAYED_HEADER.value()));
    return new SavedResponse(saved.status(), headers, saved.body());
  }

  /**
   * The default {@code onEvent} of an engine with no framework logger: a warning for {@code
   * too-large} and {@code anonymous-scope} in the {@link System.Logger} of this package, and nothing
   * for the other events (DEC-4 of the protocol).
   *
   * @return the listener
   */
  public static Consumer<IdempotencyEvent> defaultOnEvent() {
    return warnings(line -> LOGGER.log(System.Logger.Level.WARNING, line));
  }

  /**
   * A listener that writes a warning line for {@code too-large} and {@code anonymous-scope}.
   *
   * @param sink gets each line
   * @return the listener
   */
  public static Consumer<IdempotencyEvent> warnings(Consumer<String> sink) {
    return event -> {
      String text = warningOf(event.type());
      if (text != null) {
        sink.accept("[idempotency] " + event.method() + " " + event.path() + ": " + text);
      }
    };
  }

  /**
   * The text of the warning for an event.
   *
   * @param type the event
   * @return the text for {@code too-large} and {@code anonymous-scope}, else {@code null}
   */
  public static String warningOf(IdempotencyEvent.Type type) {
    return switch (type) {
      case TOO_LARGE -> "the body is over maxBodyBytes, so the request has no protection.";
      case ANONYMOUS_SCOPE ->
          "a required route has the anonymous scope, so all anonymous clients share its keys. Set the scope option.";
      default -> null;
    };
  }

  private boolean isRequired(EngineRequest request, Trace trace) {
    return options.required().test(trace.path(), trace.method()) || request.markedRequired().getAsBoolean();
  }

  private Begin problem(Problem problem, Trace trace) {
    emit(switch (problem) {
      case MISSING_KEY -> IdempotencyEvent.Type.MISSING_KEY;
      case INVALID_KEY -> IdempotencyEvent.Type.INVALID_KEY;
      case IN_PROGRESS -> IdempotencyEvent.Type.IN_PROGRESS;
      case KEY_REUSED -> IdempotencyEvent.Type.KEY_REUSED;
    }, trace);
    return new Begin.Respond(problem.response());
  }

  private void emit(IdempotencyEvent.Type type, Trace trace) {
    Duration duration = Duration.ofNanos(System.nanoTime() - trace.startedNanos());
    options.onEvent().accept(new IdempotencyEvent(type, trace.method(), trace.path(), trace.storeKey(), duration));
  }
}
