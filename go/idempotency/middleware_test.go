package idempotency_test

// The net/http middleware, against the requirements FR-6 to FR-13 and NFR-2 of the plan, and
// the events of protocol FR-9.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
)

const testKey = "8e03978e-40d5-43e8-bc93-6894a57f9324"

type setup struct {
	status  func() int
	headers map[string]string
	body    string
	panics  bool
	// gate, when set, makes the handler wait until the test closes it.
	gate chan struct{}
	// started gets a value when the handler starts.
	started chan struct{}
}

type testApp struct {
	handler http.Handler
	store   idempotency.Store
	count   atomic.Int64
	mu      sync.Mutex
	events  []idempotency.Event
}

func newApp(s setup, options idempotency.Options) *testApp {
	a := &testApp{}
	if options.Store == nil {
		options.Store = idempotency.NewMemoryStore()
	}
	a.store = options.Store
	if options.OnEvent == nil {
		options.OnEvent = func(e idempotency.Event) {
			a.mu.Lock()
			defer a.mu.Unlock()
			a.events = append(a.events, e)
		}
	}
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		count := a.count.Add(1)
		body, _ := io.ReadAll(r.Body)
		if s.started != nil {
			s.started <- struct{}{}
		}
		if s.gate != nil {
			<-s.gate
		}
		if s.panics {
			panic("boom")
		}
		status := 201
		if s.status != nil {
			status = s.status()
		}
		w.Header().Set("Content-Type", "application/json")
		for name, value := range s.headers {
			w.Header().Add(name, value)
		}
		w.WriteHeader(status)
		if s.body != "" {
			_, _ = io.WriteString(w, s.body)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"id": 40 + count, "echo": string(body)})
	})
	a.handler = idempotency.Middleware(options)(handler)
	return a
}

func (a *testApp) eventTypes() []idempotency.EventType {
	a.mu.Lock()
	defer a.mu.Unlock()
	types := []idempotency.EventType{}
	for _, e := range a.events {
		types = append(types, e.Type)
	}
	return types
}

func (a *testApp) countOf(t idempotency.EventType) int {
	n := 0
	for _, got := range a.eventTypes() {
		if got == t {
			n++
		}
	}
	return n
}

type req struct {
	method      string
	path        string
	body        string
	key         *string
	contentType string
	headers     map[string]string
}

func keyOf(k string) *string { return &k }

func (a *testApp) send(r req) *httptest.ResponseRecorder {
	request := newRequest(r)
	recorder := httptest.NewRecorder()
	a.handler.ServeHTTP(recorder, request)
	return recorder
}

func newRequest(r req) *http.Request {
	method := r.method
	if method == "" {
		method = http.MethodPost
	}
	path := r.path
	if path == "" {
		path = "/orders"
	}
	body := r.body
	if body == "" {
		body = `{"sku":"TBL-OAK-180","qty":1}`
	}
	request := httptest.NewRequest(method, path, strings.NewReader(body))
	contentType := r.contentType
	if contentType == "" {
		contentType = "application/json"
	}
	request.Header.Set("Content-Type", contentType)
	key := `"` + testKey + `"`
	if r.key != nil {
		key = *r.key
	}
	if key != "" {
		request.Header.Set("Idempotency-Key", key)
	}
	for name, value := range r.headers {
		request.Header.Set(name, value)
	}
	return request
}

func expectStatus(t *testing.T, w *httptest.ResponseRecorder, status int) {
	t.Helper()
	if w.Code != status {
		t.Fatalf("status %d, want %d (body %q)", w.Code, status, w.Body.String())
	}
}

func expectReplayed(t *testing.T, w *httptest.ResponseRecorder, replayed bool) {
	t.Helper()
	got := w.Header().Get("Idempotent-Replayed")
	if replayed && got != "true" {
		t.Fatalf("Idempotent-Replayed %q, want true", got)
	}
	if !replayed && got != "" {
		t.Fatalf("Idempotent-Replayed %q, want none", got)
	}
}

func expectProblem(t *testing.T, w *httptest.ResponseRecorder, name idempotency.ProblemName) {
	t.Helper()
	want := idempotency.Problems()[name]
	expectStatus(t, w, want.Status)
	if got := w.Header().Get("Content-Type"); got != "application/problem+json" {
		t.Fatalf("Content-Type %q, want application/problem+json", got)
	}
	if got := w.Header().Get("Content-Language"); got != "en" {
		t.Fatalf("Content-Language %q, want en", got)
	}
	var got idempotency.ProblemDetails
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got != want {
		t.Fatalf("problem %+v, want %+v", got, want)
	}
	if name == idempotency.ProblemInProgress && w.Header().Get("Retry-After") != "1" {
		t.Fatalf("Retry-After %q, want 1", w.Header().Get("Retry-After"))
	}
}

func expectCount(t *testing.T, a *testApp, n int64) {
	t.Helper()
	if got := a.count.Load(); got != n {
		t.Fatalf("the handler ran %d times, want %d", got, n)
	}
}

func TestANewKeyRunsTheHandlerOneTime(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	w := a.send(req{})
	expectStatus(t, w, 201)
	expectReplayed(t, w, false)
	expectCount(t, a, 1)
}

func TestARetryGetsTheSavedResponse(t *testing.T) {
	a := newApp(setup{headers: map[string]string{"Location": "/orders/41"}}, idempotency.Options{})
	first := a.send(req{})
	retry := a.send(req{})
	expectStatus(t, retry, 201)
	expectReplayed(t, retry, true)
	if retry.Body.String() != first.Body.String() {
		t.Fatalf("replay body %q, want %q", retry.Body.String(), first.Body.String())
	}
	if retry.Header().Get("Location") != "/orders/41" {
		t.Fatalf("replay Location %q", retry.Header().Get("Location"))
	}
	expectCount(t, a, 1)
}

func TestARetryDuringTheFirstRequestGets409(t *testing.T) {
	gate := make(chan struct{})
	started := make(chan struct{}, 1)
	a := newApp(setup{gate: gate, started: started}, idempotency.Options{})
	done := make(chan *httptest.ResponseRecorder)
	go func() { done <- a.send(req{}) }()
	<-started
	expectProblem(t, a.send(req{}), idempotency.ProblemInProgress)
	close(gate)
	expectStatus(t, <-done, 201)
	expectCount(t, a, 1)
}

func TestAKeyWithAnotherPayloadGets422(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	a.send(req{})
	expectProblem(t, a.send(req{body: `{"qty":2}`}), idempotency.ProblemKeyReused)
	expectCount(t, a, 1)
}

func TestAnotherPayloadDuringTheFirstRequestAlsoGets422(t *testing.T) {
	gate := make(chan struct{})
	started := make(chan struct{}, 1)
	a := newApp(setup{gate: gate, started: started}, idempotency.Options{})
	done := make(chan *httptest.ResponseRecorder)
	go func() { done <- a.send(req{}) }()
	<-started
	expectProblem(t, a.send(req{body: `{"qty":2}`}), idempotency.ProblemKeyReused)
	close(gate)
	<-done
}

func TestARequiredRouteRefusesARequestWithNoKey(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{Required: idempotency.RequirePaths("/orders")})
	expectProblem(t, a.send(req{key: keyOf("")}), idempotency.ProblemMissingKey)
	expectCount(t, a, 0)
	if a.countOf(idempotency.EventMissingKey) != 1 {
		t.Fatalf("events %v", a.eventTypes())
	}
}

// Regression test for issue #134.
func TestACanceledProtectedRequestDoesNotRunTheHandler(t *testing.T) {
	app := newApp(setup{}, idempotency.Options{Required: idempotency.RequireAll()})
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	request := newRequest(req{}).WithContext(ctx)
	app.handler.ServeHTTP(httptest.NewRecorder(), request)
	expectCount(t, app, 0)

	expectStatus(t, app.send(req{}), http.StatusCreated)
	expectCount(t, app, 1)
}

func TestRequireAllCoversEachRoute(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{Required: idempotency.RequireAll()})
	expectProblem(t, a.send(req{path: "/anything", key: keyOf("")}), idempotency.ProblemMissingKey)
}

func TestARequirementFunctionGetsThePathAndTheMethod(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{Required: func(path, method string) bool {
		return path == "/payments" && method == "PATCH"
	}})
	expectStatus(t, a.send(req{path: "/payments", key: keyOf("")}), 201)
	expectProblem(t, a.send(req{method: "PATCH", path: "/payments", key: keyOf("")}), idempotency.ProblemMissingKey)
}

func TestEachRouteRefusesAKeyOutOfTheFormat(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	for _, raw := range []string{`"abc"`, `"abcdefghijklmnop";a=1`, `"aaaaaaaaaaaaaaaa", "bbbbbbbbbbbbbbbb"`} {
		expectProblem(t, a.send(req{key: keyOf(raw)}), idempotency.ProblemInvalidKey)
	}
	expectCount(t, a, 0)
}

func TestTwoHeaderLinesAreOneInvalidKey(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	request := newRequest(req{})
	request.Header.Add("Idempotency-Key", `"`+testKey+`"`)
	w := httptest.NewRecorder()
	a.handler.ServeHTTP(w, request)
	expectProblem(t, w, idempotency.ProblemInvalidKey)
}

func TestARouteThatIsNotRequiredRunsWithNoKey(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	expectStatus(t, a.send(req{key: keyOf("")}), 201)
	expectStatus(t, a.send(req{key: keyOf("")}), 201)
	expectCount(t, a, 2)
	if len(a.eventTypes()) != 0 {
		t.Fatalf("events %v, want none", a.eventTypes())
	}
}

func TestAMethodOutOfTheListRunsWithNoProtection(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	expectReplayed(t, a.send(req{method: "PUT"}), false)
	expectReplayed(t, a.send(req{method: "PUT"}), false)
	expectCount(t, a, 2)
}

func TestTheMethodsOptionAddsAMethod(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{Methods: []string{"post", "put"}})
	a.send(req{method: "PUT"})
	expectReplayed(t, a.send(req{method: "PUT"}), true)
	expectCount(t, a, 1)
}

func TestAKeyIsScopedToThePrincipal(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{Scope: func(r *http.Request) string { return r.Header.Get("X-User") }})
	alice := a.send(req{headers: map[string]string{"X-User": "alice"}})
	expectReplayed(t, a.send(req{headers: map[string]string{"X-User": "bob"}}), false)
	retry := a.send(req{headers: map[string]string{"X-User": "alice"}})
	expectReplayed(t, retry, true)
	if retry.Body.String() != alice.Body.String() {
		t.Fatal("alice got the response of bob")
	}
	expectCount(t, a, 2)
}

func TestWithNoUserTheAuthorizationHeaderIsTheScope(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	a.send(req{headers: map[string]string{"Authorization": "Bearer a"}})
	expectReplayed(t, a.send(req{headers: map[string]string{"Authorization": "Bearer b"}}), false)
	expectReplayed(t, a.send(req{headers: map[string]string{"Authorization": "Bearer a"}}), true)
	expectCount(t, a, 2)
}

func TestAKeyIsScopedToTheMethodAndThePath(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	a.send(req{})
	expectReplayed(t, a.send(req{method: "PATCH"}), false)
	expectReplayed(t, a.send(req{path: "/invoices"}), false)
	expectCount(t, a, 3)
}

func TestAnotherQueryStringIsAnotherFingerprint(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	a.send(req{path: "/orders?draft=1"})
	expectProblem(t, a.send(req{path: "/orders?draft=2"}), idempotency.ProblemKeyReused)
}

func TestAServerErrorReleasesTheKey(t *testing.T) {
	statuses := []int{500, 201}
	a := newApp(setup{status: func() int { s := statuses[0]; statuses = statuses[1:]; return s }}, idempotency.Options{})
	expectStatus(t, a.send(req{}), 500)
	second := a.send(req{})
	expectStatus(t, second, 201)
	expectReplayed(t, second, false)
	expectCount(t, a, 2)
}

func TestA408A425AndA429ReleaseTheKey(t *testing.T) {
	for _, status := range []int{408, 425, 429} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			statuses := []int{status, 201}
			a := newApp(setup{status: func() int { s := statuses[0]; statuses = statuses[1:]; return s }},
				idempotency.Options{SaveServerErrors: true})
			expectStatus(t, a.send(req{}), status)
			expectStatus(t, a.send(req{}), 201)
			expectCount(t, a, 2)
		})
	}
}

func TestAPanicReleasesTheKeyAndGoesOnToTheServer(t *testing.T) {
	a := newApp(setup{panics: true}, idempotency.Options{})
	func() {
		defer func() {
			if recover() == nil {
				t.Fatal("the panic did not go on")
			}
		}()
		a.send(req{})
	}()
	if a.countOf(idempotency.EventReleased) != 1 {
		t.Fatalf("events %v, want a release", a.eventTypes())
	}
	a2 := newApp(setup{}, idempotency.Options{Store: a.store})
	expectStatus(t, a2.send(req{}), 201)
}

func TestRecordCleanupHasADeadlineAfterRequestCancellation(t *testing.T) {
	for _, abort := range []bool{false, true} {
		operation := "complete"
		if abort {
			operation = "release"
		}
		t.Run(operation, func(t *testing.T) {
			t.Parallel()
			store := &waitingCleanupStore{Store: idempotency.NewMemoryStore()}
			ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
			defer cancel()
			handler := idempotency.Middleware(idempotency.Options{Store: store})(http.HandlerFunc(func(w http.ResponseWriter, request *http.Request) {
				cancel()
				if err := request.Context().Err(); !errors.Is(err, context.Canceled) {
					t.Fatalf("handler context error = %v, want context canceled", err)
				}
				if abort {
					panic(http.ErrAbortHandler)
				}
				w.WriteHeader(http.StatusCreated)
			}))
			request := httptest.NewRequestWithContext(ctx, http.MethodPost, "/orders", nil)
			request.Header.Set(idempotency.KeyHeader, testKey)
			response := httptest.NewRecorder()
			func() {
				defer func() {
					if recovered := recover(); abort && recovered != http.ErrAbortHandler || !abort && recovered != nil {
						t.Fatalf("unexpected handler panic: %v", recovered)
					}
				}()
				handler.ServeHTTP(response, request)
			}()
			if store.released != abort || !errors.Is(store.err, context.DeadlineExceeded) {
				t.Fatalf("cleanup = (released %t, %v), want (released %t, deadline exceeded)", store.released, store.err, abort)
			}
			if !abort {
				expectStatus(t, response, http.StatusCreated)
			}
		})
	}
}

type waitingCleanupStore struct {
	idempotency.Store
	released bool
	err      error
}

func (store *waitingCleanupStore) Complete(ctx context.Context, _ string, _ string, _ idempotency.SavedResponse, _ time.Duration) error {
	return store.wait(ctx)
}

func (store *waitingCleanupStore) Release(ctx context.Context, _ string, _ string) error {
	store.released = true
	return store.wait(ctx)
}

func (store *waitingCleanupStore) wait(ctx context.Context) error {
	deadline, ok := ctx.Deadline()
	if !ok || time.Until(deadline) > 10*time.Second {
		store.err = errors.New("store context has no short deadline")
		return store.err
	}
	<-ctx.Done()
	store.err = ctx.Err()
	return store.err
}

func TestSaveServerErrorsSavesA500(t *testing.T) {
	a := newApp(setup{status: func() int { return 500 }}, idempotency.Options{SaveServerErrors: true})
	a.send(req{})
	retry := a.send(req{})
	expectStatus(t, retry, 500)
	expectReplayed(t, retry, true)
	expectCount(t, a, 1)
}

func TestA4xxOfTheHandlerIsSaved(t *testing.T) {
	a := newApp(setup{status: func() int { return 404 }}, idempotency.Options{})
	a.send(req{})
	retry := a.send(req{})
	expectStatus(t, retry, 404)
	expectReplayed(t, retry, true)
	expectCount(t, a, 1)
}

func TestARecordExpiresAfterTheTTL(t *testing.T) {
	clock := newFakeClock()
	a := newApp(setup{}, idempotency.Options{Store: idempotency.NewMemoryStore(idempotency.WithClock(clock.Now)), TTL: time.Second})
	a.send(req{})
	clock.Advance(1001 * time.Millisecond)
	expectReplayed(t, a.send(req{}), false)
	expectCount(t, a, 2)
}

func TestALockExpiresAfterTheLockTimeout(t *testing.T) {
	clock := newFakeClock()
	store := idempotency.NewMemoryStore(idempotency.WithClock(clock.Now))
	var a *testApp
	var live, expired *httptest.ResponseRecorder
	a = newApp(setup{status: func() int {
		if a.count.Load() == 1 {
			// The first request is still in the handler, so its lock is in the store.
			clock.Advance(2 * time.Second)
			live = a.send(req{})
			clock.Advance(time.Millisecond)
			expired = a.send(req{})
		}
		return 201
	}}, idempotency.Options{Store: store, LockTimeout: 2 * time.Second})
	expectStatus(t, a.send(req{}), 201)
	expectProblem(t, live, idempotency.ProblemInProgress)
	expectStatus(t, expired, 201)
	expectReplayed(t, expired, false)
	expectCount(t, a, 2)
}

func TestAReplayHasTheAllowedHeadersAndNeverSetCookie(t *testing.T) {
	a := newApp(setup{headers: map[string]string{
		"Location": "/orders/41", "Set-Cookie": "session=abc", "X-Request-Id": "r1", "ETag": `"v1"`,
	}}, idempotency.Options{})
	first := a.send(req{})
	if first.Header().Get("Set-Cookie") == "" {
		t.Fatal("the first response has no Set-Cookie")
	}
	retry := a.send(req{})
	for _, name := range []string{"Location", "ETag", "Content-Type"} {
		if retry.Header().Get(name) != first.Header().Get(name) {
			t.Fatalf("replay %s %q, want %q", name, retry.Header().Get(name), first.Header().Get(name))
		}
	}
	for _, name := range []string{"Set-Cookie", "X-Request-Id"} {
		if retry.Header().Get(name) != "" {
			t.Fatalf("replay has %s", name)
		}
	}
}

func TestSaveHeadersKeepsMoreHeaders(t *testing.T) {
	a := newApp(setup{headers: map[string]string{"X-Request-Id": "r1"}}, idempotency.Options{SaveHeaders: []string{"x-request-id"}})
	a.send(req{})
	if got := a.send(req{}).Header().Get("X-Request-Id"); got != "r1" {
		t.Fatalf("replay X-Request-Id %q, want r1", got)
	}
}

func TestARepeatedHeaderKeepsEachValue(t *testing.T) {
	handler := idempotency.Middleware(idempotency.Options{Store: idempotency.NewMemoryStore()})(
		http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Add("Link", "</a>; rel=a")
			w.Header().Add("Link", "</b>; rel=b")
			w.WriteHeader(201)
		}))
	handler.ServeHTTP(httptest.NewRecorder(), newRequest(req{}))
	retry := httptest.NewRecorder()
	handler.ServeHTTP(retry, newRequest(req{}))
	expectReplayed(t, retry, true)
	if got := retry.Header().Values("Link"); len(got) != 2 || got[0] != "</a>; rel=a" || got[1] != "</b>; rel=b" {
		t.Fatalf("replay Link %v", got)
	}
}

func TestAResponseOverMaxResponseBytesReplaysWithAnEmptyBody(t *testing.T) {
	a := newApp(setup{body: strings.Repeat("x", 2000), headers: map[string]string{"Location": "/orders/41"}},
		idempotency.Options{MaxResponseBytes: 1000})
	if first := a.send(req{}); first.Body.Len() != 2000 {
		t.Fatalf("first body %d bytes, want 2000", first.Body.Len())
	}
	retry := a.send(req{})
	expectStatus(t, retry, 201)
	expectReplayed(t, retry, true)
	if retry.Header().Get("Location") != "/orders/41" || retry.Body.Len() != 0 {
		t.Fatalf("replay Location %q, body %d bytes", retry.Header().Get("Location"), retry.Body.Len())
	}
}

func TestABodyOverMaxBodyBytesPassesWithNoProtection(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{MaxBodyBytes: 10})
	body := `{"note":"a long body"}`
	first := a.send(req{body: body})
	a.send(req{body: body})
	expectCount(t, a, 2)
	if a.countOf(idempotency.EventTooLarge) != 2 {
		t.Fatalf("events %v, want too-large", a.eventTypes())
	}
	var echo struct{ Echo string }
	if err := json.Unmarshal(first.Body.Bytes(), &echo); err != nil || echo.Echo != body {
		t.Fatalf("the handler got %q, want the full body", echo.Echo)
	}
}

func TestAContentLengthOverMaxBodyBytesPassesBeforeTheRead(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{MaxBodyBytes: 10})
	request := newRequest(req{body: `{"note":"a long body"}`})
	// A read of this body fails, so a 201 shows that the middleware did not read it.
	request.Body = io.NopCloser(errReader{})
	w := httptest.NewRecorder()
	a.handler.ServeHTTP(w, request)
	expectStatus(t, w, 201)
	if a.countOf(idempotency.EventTooLarge) != 1 {
		t.Fatalf("events %v", a.eventTypes())
	}
}

type errReader struct{}

func (errReader) Read([]byte) (int, error) { return 0, errors.New("a read of the body") }

func TestABodyThatFailsToReadGives500(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	request := newRequest(req{})
	request.Body = io.NopCloser(errReader{})
	request.ContentLength = -1
	w := httptest.NewRecorder()
	a.handler.ServeHTTP(w, request)
	expectStatus(t, w, 500)
	expectCount(t, a, 0)
}

func TestTheHandlerGetsTheBody(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	var got struct{ Echo string }
	if err := json.Unmarshal(a.send(req{body: `{"qty":3}`}).Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.Echo != `{"qty":3}` {
		t.Fatalf("the handler got %q", got.Echo)
	}
}

func multipartBody(t *testing.T) (string, string) {
	t.Helper()
	var buffer bytes.Buffer
	writer := multipart.NewWriter(&buffer)
	_ = writer.WriteField("sku", "TBL-OAK-180")
	_ = writer.WriteField("qty", "1")
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return buffer.String(), writer.FormDataContentType()
}

func TestTwoMultipartRequestsWithOtherBoundariesAreTheSameRequest(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	body1, type1 := multipartBody(t)
	body2, type2 := multipartBody(t)
	if type1 == type2 {
		t.Fatal("the two boundaries are equal")
	}
	a.send(req{body: body1, contentType: type1})
	expectReplayed(t, a.send(req{body: body2, contentType: type2}), true)
	expectCount(t, a, 1)
}

func TestTheAnonymousScopeOnARequiredRouteIsReportedOneTime(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{Required: idempotency.RequirePaths("/payments", "/refunds")})
	a.send(req{path: "/payments"})
	a.send(req{path: "/refunds"})
	if n := a.countOf(idempotency.EventAnonymousScope); n != 1 {
		t.Fatalf("anonymous-scope reported %d times, want 1", n)
	}
}

func TestAnOptionalRouteWithTheAnonymousScopeReportsNothing(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	a.send(req{})
	if n := a.countOf(idempotency.EventAnonymousScope); n != 0 {
		t.Fatalf("anonymous-scope reported %d times", n)
	}
}

func TestARequiredRouteWithAUserReportsNothing(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{Required: idempotency.RequireAll(), Scope: func(*http.Request) string { return "42" }})
	a.send(req{})
	if n := a.countOf(idempotency.EventAnonymousScope); n != 0 {
		t.Fatalf("anonymous-scope reported %d times", n)
	}
}

func TestEachEventHasTheRouteAHashedStoreKeyAndADuration(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	started := time.Now()
	a.send(req{})
	elapsed := time.Since(started)
	a.send(req{})
	if got := a.eventTypes(); fmt.Sprint(got) != "[claimed saved replayed]" {
		t.Fatalf("events %v", got)
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, e := range a.events {
		if e.Method != "POST" || e.Path != "/orders" {
			t.Fatalf("event %+v", e)
		}
		if !regexp.MustCompile(`^[0-9a-f]{64}$`).MatchString(e.StoreKey) {
			t.Fatalf("store key %q", e.StoreKey)
		}
		if e.Duration <= 0 {
			t.Fatalf("the duration of %s is %v, want more than 0", e.Type, e.Duration)
		}
	}
	// The two events of the first request count from its start.
	if claimed, saved := a.events[0].Duration, a.events[1].Duration; claimed >= saved || saved > elapsed {
		t.Fatalf("durations: claimed %v, saved %v, request %v", claimed, saved, elapsed)
	}
}

func TestThePathIsAsReceived(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	a.send(req{path: "/c/caf%C3%A9"})
	expectReplayed(t, a.send(req{path: "/c/caf%C3%A9"}), true)
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.events[0].Path != "/c/caf%C3%A9" {
		t.Fatalf("event path %q", a.events[0].Path)
	}
	want := idempotency.StoreKey("anonymous", "POST", "/c/caf%C3%A9", testKey)
	if a.events[0].StoreKey != want {
		t.Fatalf("store key %q, want %q", a.events[0].StoreKey, want)
	}
}

func TestAnEmptyBodyGetsAReplay(t *testing.T) {
	a := newApp(setup{}, idempotency.Options{})
	request := func() *httptest.ResponseRecorder {
		r := newRequest(req{contentType: "text/plain"})
		r.Body = http.NoBody
		r.ContentLength = 0
		w := httptest.NewRecorder()
		a.handler.ServeHTTP(w, r)
		return w
	}
	expectReplayed(t, request(), false)
	expectReplayed(t, request(), true)
}

// failingStore fails each call.
type failingStore struct{}

var errStore = errors.New("the store is down")

func (failingStore) Claim(context.Context, string, string, time.Duration) (idempotency.Claim, error) {
	return idempotency.Claim{}, errStore
}
func (failingStore) Complete(context.Context, string, string, idempotency.SavedResponse, time.Duration) error {
	return errStore
}
func (failingStore) Release(context.Context, string, string) error { return errStore }

func TestAStoreErrorGives500AndALogLine(t *testing.T) {
	var log bytes.Buffer
	a := newApp(setup{}, idempotency.Options{
		Store:  failingStore{},
		Logger: slog.New(slog.NewTextHandler(&log, nil)),
	})
	expectStatus(t, a.send(req{}), 500)
	expectCount(t, a, 0)
	if !strings.Contains(log.String(), "the store is down") {
		t.Fatalf("log %q", log.String())
	}
}

func TestTheDefaultOnEventWritesADebugLineForEachEvent(t *testing.T) {
	var log bytes.Buffer
	logger := slog.New(slog.NewTextHandler(&log, &slog.HandlerOptions{Level: slog.LevelDebug}))
	handler := idempotency.Middleware(idempotency.Options{
		Store:    idempotency.NewMemoryStore(),
		Logger:   logger,
		Required: idempotency.RequireAll(),
	})(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(201) }))
	for range 2 {
		handler.ServeHTTP(httptest.NewRecorder(), newRequest(req{}))
	}
	lines := strings.Split(strings.TrimSpace(log.String()), "\n")
	if len(lines) != 4 {
		t.Fatalf("log lines %q, want 4", lines)
	}
	for i, want := range []string{"level=WARN", "level=DEBUG", "level=DEBUG", "level=DEBUG"} {
		if !strings.Contains(lines[i], want) {
			t.Fatalf("line %d %q, want %s", i, lines[i], want)
		}
	}
	for i, event := range []string{"anonymous-scope", "claimed", "saved", "replayed"} {
		if !strings.Contains(lines[i], "event="+event) || !strings.Contains(lines[i], "path=/orders") {
			t.Fatalf("line %d %q, want event=%s", i, lines[i], event)
		}
	}
}

func TestTheMiddlewareNeedsAStore(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("Middleware with no store did not panic")
		}
	}()
	idempotency.Middleware(idempotency.Options{})
}

func TestAHandlerThatFlushesStreamsAndIsSaved(t *testing.T) {
	store := idempotency.NewMemoryStore()
	handler := idempotency.Middleware(idempotency.Options{Store: store})(
		http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "text/plain")
			_, _ = io.WriteString(w, "one ")
			if err := http.NewResponseController(w).Flush(); err != nil {
				t.Errorf("Flush: %v", err)
			}
			_, _ = io.WriteString(w, "two")
		}))
	first := httptest.NewRecorder()
	handler.ServeHTTP(first, newRequest(req{}))
	if !first.Flushed || first.Body.String() != "one two" || first.Code != 200 {
		t.Fatalf("first: flushed %v, status %d, body %q", first.Flushed, first.Code, first.Body.String())
	}
	retry := httptest.NewRecorder()
	handler.ServeHTTP(retry, newRequest(req{}))
	expectReplayed(t, retry, true)
	if retry.Body.String() != "one two" || retry.Code != 200 {
		t.Fatalf("replay: status %d, body %q", retry.Code, retry.Body.String())
	}
}

func TestAHandlerThatWritesNothingIsSavedAs200(t *testing.T) {
	handler := idempotency.Middleware(idempotency.Options{Store: idempotency.NewMemoryStore()})(
		http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	first := httptest.NewRecorder()
	handler.ServeHTTP(first, newRequest(req{}))
	retry := httptest.NewRecorder()
	handler.ServeHTTP(retry, newRequest(req{}))
	expectStatus(t, retry, 200)
	expectReplayed(t, retry, true)
}

func TestA204HasNoBodyInTheReplay(t *testing.T) {
	handler := idempotency.Middleware(idempotency.Options{Store: idempotency.NewMemoryStore()})(
		http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.WriteHeader(204)
			if _, err := io.WriteString(w, "nope"); !errors.Is(err, http.ErrBodyNotAllowed) {
				t.Errorf("a body on 204: %v, want ErrBodyNotAllowed", err)
			}
		}))
	handler.ServeHTTP(httptest.NewRecorder(), newRequest(req{}))
	retry := httptest.NewRecorder()
	handler.ServeHTTP(retry, newRequest(req{}))
	expectStatus(t, retry, 204)
	if retry.Body.Len() != 0 {
		t.Fatalf("replay body %q", retry.Body.String())
	}
}
