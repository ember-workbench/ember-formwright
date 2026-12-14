package ginidem_test

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/gin-gonic/gin"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	ginidem "github.com/ember-workbench/ember-formwright/go/idempotency/gin"
)

const key = `"8e03978e-40d5-43e8-bc93-6894a57f9324"`

func init() {
	gin.SetMode(gin.TestMode)
}

func send(r http.Handler, method, path, body string, headers map[string]string) *httptest.ResponseRecorder {
	request := httptest.NewRequest(method, path, strings.NewReader(body))
	request.Header.Set("Content-Type", "application/json")
	for name, value := range headers {
		request.Header.Set(name, value)
	}
	w := httptest.NewRecorder()
	r.ServeHTTP(w, request)
	return w
}

func post(r http.Handler, headers map[string]string) *httptest.ResponseRecorder {
	if headers == nil {
		headers = map[string]string{}
	}
	if _, ok := headers["Idempotency-Key"]; !ok {
		headers["Idempotency-Key"] = key
	}
	return send(r, http.MethodPost, "/orders", `{"sku":"TBL-OAK-180","qty":1}`, headers)
}

func options(o ginidem.Options) ginidem.Options {
	if o.Store == nil {
		o.Store = idempotency.NewMemoryStore()
	}
	if o.OnEvent == nil {
		o.OnEvent = func(idempotency.Event) {}
	}
	return o
}

func orders(count *atomic.Int64, status int) gin.HandlerFunc {
	return func(c *gin.Context) {
		n := count.Add(1)
		body, _ := c.GetRawData()
		c.Header("Location", "/orders/41")
		c.SetCookie("session", "abc", 60, "/", "", false, true)
		c.JSON(status, gin.H{"id": 40 + n, "echo": string(body)})
	}
}

func TestARetryGetsTheSavedResponseAndTheHandlerRunsOneTime(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{})))
	r.POST("/orders", orders(&count, 201))
	first := post(r, nil)
	retry := post(r, nil)
	if first.Code != 201 || retry.Code != 201 {
		t.Fatalf("statuses %d %d", first.Code, retry.Code)
	}
	if first.Header().Get("Idempotent-Replayed") != "" || retry.Header().Get("Idempotent-Replayed") != "true" {
		t.Fatal("the replay header is wrong")
	}
	if retry.Body.String() != first.Body.String() || retry.Header().Get("Location") != "/orders/41" {
		t.Fatalf("replay %q %q", retry.Body.String(), retry.Header().Get("Location"))
	}
	if !strings.HasPrefix(retry.Header().Get("Content-Type"), "application/json") {
		t.Fatalf("replay Content-Type %q", retry.Header().Get("Content-Type"))
	}
	if first.Header().Get("Set-Cookie") == "" || retry.Header().Get("Set-Cookie") != "" {
		t.Fatal("Set-Cookie must be in the first response only")
	}
	if count.Load() != 1 {
		t.Fatalf("the handler ran %d times", count.Load())
	}
}

func TestTheHandlerGetsTheBody(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{})))
	r.POST("/orders", func(c *gin.Context) {
		count.Add(1)
		var order struct {
			Sku string `json:"sku"`
			Qty int    `json:"qty"`
		}
		if err := c.ShouldBindJSON(&order); err != nil {
			c.AbortWithStatus(400)
			return
		}
		c.JSON(201, order)
	})
	w := post(r, nil)
	if w.Code != 201 || w.Body.String() != `{"sku":"TBL-OAK-180","qty":1}` {
		t.Fatalf("%d %q", w.Code, w.Body.String())
	}
}

func TestAProblemStopsTheRequestBeforeTheHandler(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{})))
	r.POST("/orders", orders(&count, 201))
	w := post(r, map[string]string{"Idempotency-Key": `"abc"`})
	if w.Code != 400 || w.Header().Get("Content-Type") != "application/problem+json" || count.Load() != 0 {
		t.Fatalf("%d %q, handler ran %d times", w.Code, w.Header().Get("Content-Type"), count.Load())
	}
	if !strings.Contains(w.Body.String(), "#invalid-key") {
		t.Fatalf("body %q", w.Body.String())
	}
}

func TestARequiredAppRefusesARequestWithNoKey(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{Required: idempotency.RequireAll()})))
	r.POST("/orders", orders(&count, 201))
	w := post(r, map[string]string{"Idempotency-Key": ""})
	if w.Code != 400 || !strings.Contains(w.Body.String(), "#missing-key") || count.Load() != 0 {
		t.Fatalf("%d %q", w.Code, w.Body.String())
	}
}

func TestAPanicReleasesTheKeyAndRecoveryAnswers500(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(gin.RecoveryWithWriter(io.Discard), ginidem.New(options(ginidem.Options{})))
	r.POST("/orders", func(c *gin.Context) {
		if count.Add(1) == 1 {
			panic("boom")
		}
		c.JSON(201, gin.H{"ok": true})
	})
	if w := post(r, nil); w.Code != 500 {
		t.Fatalf("status %d, want 500", w.Code)
	}
	retry := post(r, nil)
	if retry.Code != 201 || retry.Header().Get("Idempotent-Replayed") != "" {
		t.Fatalf("retry %d %q", retry.Code, retry.Header().Get("Idempotent-Replayed"))
	}
}

func TestARecoveryAfterTheMiddlewareGives500AndReleasesTheKey(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{})), gin.RecoveryWithWriter(io.Discard))
	r.POST("/orders", func(c *gin.Context) {
		if count.Add(1) == 1 {
			panic("boom")
		}
		c.JSON(201, gin.H{"ok": true})
	})
	if w := post(r, nil); w.Code != 500 {
		t.Fatalf("status %d, want 500", w.Code)
	}
	if retry := post(r, nil); retry.Code != 201 {
		t.Fatalf("retry %d", retry.Code)
	}
}

func TestSaveServerErrorsSavesA500OfTheHandler(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{SaveServerErrors: true})))
	r.POST("/orders", orders(&count, 500))
	post(r, nil)
	retry := post(r, nil)
	if retry.Code != 500 || retry.Header().Get("Idempotent-Replayed") != "true" || count.Load() != 1 {
		t.Fatalf("retry %d, handler ran %d times", retry.Code, count.Load())
	}
}

func TestTheScopeHookReadsTheGinContext(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(func(c *gin.Context) { c.Set("userID", c.GetHeader("X-User")); c.Next() })
	r.Use(ginidem.New(options(ginidem.Options{Scope: func(c *gin.Context) string { return c.GetString("userID") }})))
	r.POST("/orders", orders(&count, 201))
	post(r, map[string]string{"X-User": "alice"})
	if w := post(r, map[string]string{"X-User": "bob"}); w.Header().Get("Idempotent-Replayed") != "" {
		t.Fatal("bob got the response of alice")
	}
	if w := post(r, map[string]string{"X-User": "alice"}); w.Header().Get("Idempotent-Replayed") != "true" {
		t.Fatal("alice got no replay")
	}
}

func TestTheDefaultScopeIsTheUserOfBasicAuth(t *testing.T) {
	var count atomic.Int64
	var scopes []string
	r := gin.New()
	r.Use(gin.BasicAuth(gin.Accounts{"alice": "one", "bob": "two"}))
	r.Use(ginidem.New(options(ginidem.Options{OnEvent: func(e idempotency.Event) {
		if e.Type == idempotency.EventClaimed {
			scopes = append(scopes, e.StoreKey)
		}
	}})))
	r.POST("/orders", orders(&count, 201))
	request := httptest.NewRequest(http.MethodPost, "/orders", strings.NewReader("{}"))
	request.SetBasicAuth("alice", "one")
	request.Header.Set("Idempotency-Key", key)
	r.ServeHTTP(httptest.NewRecorder(), request)
	want := idempotency.StoreKey("user:alice", "POST", "/orders", strings.Trim(key, `"`))
	if len(scopes) != 1 || scopes[0] != want {
		t.Fatalf("store keys %v, want %s", scopes, want)
	}
}

func TestAGETPasses(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{Required: idempotency.RequireAll()})))
	r.GET("/orders", func(c *gin.Context) { count.Add(1); c.String(200, "ok") })
	for range 2 {
		if w := send(r, http.MethodGet, "/orders", "", nil); w.Code != 200 || w.Body.String() != "ok" {
			t.Fatalf("%d %q", w.Code, w.Body.String())
		}
	}
	if count.Load() != 2 {
		t.Fatalf("the handler ran %d times", count.Load())
	}
}

func TestAStatusWithNoBodyIsSaved(t *testing.T) {
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{})))
	r.POST("/orders", func(c *gin.Context) { c.Header("Location", "/orders/41"); c.Status(http.StatusAccepted) })
	if first := post(r, nil); first.Code != 202 {
		t.Fatalf("first %d", first.Code)
	}
	retry := post(r, nil)
	if retry.Code != 202 || retry.Header().Get("Idempotent-Replayed") != "true" || retry.Header().Get("Location") != "/orders/41" {
		t.Fatalf("retry %d %v", retry.Code, retry.Header())
	}
}

func TestAStatusThatTheHandlerChangesBeforeTheBodyIsTheStatus(t *testing.T) {
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{})))
	r.POST("/orders", func(c *gin.Context) {
		c.Status(http.StatusAccepted)
		c.String(http.StatusCreated, "made")
	})
	post(r, nil)
	retry := post(r, nil)
	if retry.Code != 201 || retry.Body.String() != "made" {
		t.Fatalf("retry %d %q", retry.Code, retry.Body.String())
	}
}

func TestAStreamIsSentAndSaved(t *testing.T) {
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{})))
	r.POST("/orders", func(c *gin.Context) {
		parts := []string{"one ", "two"}
		c.Stream(func(w io.Writer) bool {
			_, _ = io.WriteString(w, parts[0])
			parts = parts[1:]
			return len(parts) > 0
		})
	})
	first := streamPost(r)
	if first.Body.String() != "one two" || !first.Flushed {
		t.Fatalf("first %q flushed %v", first.Body.String(), first.Flushed)
	}
	retry := streamPost(r)
	if retry.Body.String() != "one two" || retry.Header().Get("Idempotent-Replayed") != "true" {
		t.Fatalf("retry %q", retry.Body.String())
	}
}

// closeNotifier is a recorder with CloseNotify, as c.Stream needs, like the one of the Gin
// tests.
type closeNotifier struct {
	*httptest.ResponseRecorder
}

func (closeNotifier) CloseNotify() <-chan bool { return make(chan bool) }

func streamPost(r http.Handler) *httptest.ResponseRecorder {
	request := httptest.NewRequest(http.MethodPost, "/orders", strings.NewReader("{}"))
	request.Header.Set("Idempotency-Key", key)
	w := closeNotifier{httptest.NewRecorder()}
	r.ServeHTTP(w, request)
	return w.ResponseRecorder
}

func TestAnAbortedRequestIsSaved(t *testing.T) {
	var count atomic.Int64
	r := gin.New()
	r.Use(ginidem.New(options(ginidem.Options{})))
	r.POST("/orders", func(c *gin.Context) {
		count.Add(1)
		c.AbortWithStatusJSON(http.StatusUnprocessableEntity, gin.H{"error": "qty"})
	})
	post(r, nil)
	retry := post(r, nil)
	if retry.Code != 422 || retry.Header().Get("Idempotent-Replayed") != "true" || count.Load() != 1 {
		t.Fatalf("retry %d, handler ran %d times", retry.Code, count.Load())
	}
}
