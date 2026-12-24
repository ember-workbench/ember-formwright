package echoidem_test

import (
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/labstack/echo/v5"
	"github.com/labstack/echo/v5/middleware"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	echoidem "github.com/ember-workbench/ember-formwright/go/idempotency/echo"
)

const key = `"8e03978e-40d5-43e8-bc93-6894a57f9324"`

func newEcho() *echo.Echo {
	e := echo.New()
	e.Logger = slog.New(slog.NewTextHandler(io.Discard, nil))
	return e
}

func post(h http.Handler, headers map[string]string) *httptest.ResponseRecorder {
	request := httptest.NewRequest(http.MethodPost, "/orders", strings.NewReader(`{"sku":"TBL-OAK-180","qty":1}`))
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Idempotency-Key", key)
	for name, value := range headers {
		request.Header.Set(name, value)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, request)
	return w
}

func options(o echoidem.Options) echoidem.Options {
	if o.Store == nil {
		o.Store = idempotency.NewMemoryStore()
	}
	if o.OnEvent == nil {
		o.OnEvent = func(idempotency.Event) {}
	}
	return o
}

func orders(count *atomic.Int64, status int) echo.HandlerFunc {
	return func(c *echo.Context) error {
		n := count.Add(1)
		body, _ := io.ReadAll(c.Request().Body)
		c.Response().Header().Set("Location", "/orders/41")
		http.SetCookie(c.Response(), &http.Cookie{Name: "session", Value: "abc"})
		return c.JSON(status, map[string]any{"id": 40 + n, "echo": string(body)})
	}
}

func TestARetryGetsTheSavedResponseAndTheHandlerRunsOneTime(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{})))
	e.POST("/orders", orders(&count, 201))
	first := post(e, nil)
	retry := post(e, nil)
	if first.Code != 201 || retry.Code != 201 {
		t.Fatalf("statuses %d %d", first.Code, retry.Code)
	}
	if first.Header().Get("Idempotent-Replayed") != "" || retry.Header().Get("Idempotent-Replayed") != "true" {
		t.Fatal("the replay header is wrong")
	}
	if retry.Body.String() != first.Body.String() || retry.Header().Get("Location") != "/orders/41" {
		t.Fatalf("replay %q %q", retry.Body.String(), retry.Header().Get("Location"))
	}
	if !strings.Contains(first.Body.String(), `"echo":"{\"sku\":\"TBL-OAK-180\",\"qty\":1}"`) {
		t.Fatalf("the handler did not get the body: %q", first.Body.String())
	}
	if first.Header().Get("Set-Cookie") == "" || retry.Header().Get("Set-Cookie") != "" {
		t.Fatal("Set-Cookie must be in the first response only")
	}
	if count.Load() != 1 {
		t.Fatalf("the handler ran %d times", count.Load())
	}
}

func TestBindReadsTheBody(t *testing.T) {
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{})))
	e.POST("/orders", func(c *echo.Context) error {
		var order struct {
			Sku string `json:"sku"`
			Qty int    `json:"qty"`
		}
		if err := c.Bind(&order); err != nil {
			return err
		}
		return c.JSON(201, order)
	})
	if w := post(e, nil); w.Code != 201 || strings.TrimSpace(w.Body.String()) != `{"sku":"TBL-OAK-180","qty":1}` {
		t.Fatalf("%d %q", w.Code, w.Body.String())
	}
}

func TestAProblemStopsTheRequestBeforeTheHandler(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{})))
	e.POST("/orders", orders(&count, 201))
	w := post(e, map[string]string{"Idempotency-Key": `"abc"`})
	if w.Code != 400 || w.Header().Get("Content-Type") != "application/problem+json" || count.Load() != 0 {
		t.Fatalf("%d %q, the handler ran %d times", w.Code, w.Header().Get("Content-Type"), count.Load())
	}
}

func TestARequiredAppRefusesARequestWithNoKey(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{Required: idempotency.RequireAll()})))
	e.POST("/orders", orders(&count, 201))
	w := post(e, map[string]string{"Idempotency-Key": ""})
	if w.Code != 400 || !strings.Contains(w.Body.String(), "#missing-key") || count.Load() != 0 {
		t.Fatalf("%d %q", w.Code, w.Body.String())
	}
}

func TestAnErrorOfTheHandlerReleasesTheKeyAndGoesToTheErrorHandler(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{SaveServerErrors: true})))
	e.POST("/orders", func(c *echo.Context) error {
		if count.Add(1) == 1 {
			return errors.New("boom")
		}
		return c.JSON(201, map[string]bool{"ok": true})
	})
	if w := post(e, nil); w.Code != 500 {
		t.Fatalf("status %d, want 500", w.Code)
	}
	if retry := post(e, nil); retry.Code != 201 || retry.Header().Get("Idempotent-Replayed") != "" {
		t.Fatalf("retry %d", retry.Code)
	}
}

func TestAnHTTPErrorReleasesTheKey(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{})))
	e.POST("/orders", func(c *echo.Context) error {
		count.Add(1)
		return echo.NewHTTPError(http.StatusUnprocessableEntity, "qty")
	})
	for range 2 {
		if w := post(e, nil); w.Code != 422 || w.Header().Get("Idempotent-Replayed") != "" {
			t.Fatalf("status %d", w.Code)
		}
	}
	if count.Load() != 2 {
		t.Fatalf("the handler ran %d times", count.Load())
	}
}

func TestAPanicReleasesTheKeyAndRecoverAnswers500(t *testing.T) {
	for _, order := range []string{"recover first", "recover last"} {
		t.Run(order, func(t *testing.T) {
			var count atomic.Int64
			e := newEcho()
			if order == "recover first" {
				e.Use(middleware.Recover(), echoidem.New(options(echoidem.Options{})))
			} else {
				e.Use(echoidem.New(options(echoidem.Options{})), middleware.Recover())
			}
			e.POST("/orders", func(c *echo.Context) error {
				if count.Add(1) == 1 {
					panic("boom")
				}
				return c.JSON(201, map[string]bool{"ok": true})
			})
			if w := post(e, nil); w.Code != 500 {
				t.Fatalf("status %d, want 500", w.Code)
			}
			if retry := post(e, nil); retry.Code != 201 {
				t.Fatalf("retry %d", retry.Code)
			}
		})
	}
}

func TestAHandlerThatWritesThenFailsSendsWhatItWrote(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{})))
	e.POST("/orders", func(c *echo.Context) error {
		count.Add(1)
		_ = c.String(202, "partial")
		return errors.New("late")
	})
	w := post(e, nil)
	if w.Code != 202 || w.Body.String() != "partial" {
		t.Fatalf("%d %q", w.Code, w.Body.String())
	}
	post(e, nil)
	if count.Load() != 2 {
		t.Fatalf("the handler ran %d times, want 2: an error releases the key", count.Load())
	}
}

func TestSaveServerErrorsSavesA500OfTheHandler(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{SaveServerErrors: true})))
	e.POST("/orders", orders(&count, 500))
	post(e, nil)
	retry := post(e, nil)
	if retry.Code != 500 || retry.Header().Get("Idempotent-Replayed") != "true" || count.Load() != 1 {
		t.Fatalf("retry %d, the handler ran %d times", retry.Code, count.Load())
	}
}

func TestTheScopeHookReadsTheEchoContext(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(func(next echo.HandlerFunc) echo.HandlerFunc {
		return func(c *echo.Context) error {
			c.Set("userID", c.Request().Header.Get("X-User"))
			return next(c)
		}
	})
	e.Use(echoidem.New(options(echoidem.Options{Scope: func(c *echo.Context) string {
		id, _ := c.Get("userID").(string)
		return id
	}})))
	e.POST("/orders", orders(&count, 201))
	post(e, map[string]string{"X-User": "alice"})
	if w := post(e, map[string]string{"X-User": "bob"}); w.Header().Get("Idempotent-Replayed") != "" {
		t.Fatal("bob got the response of alice")
	}
	if w := post(e, map[string]string{"X-User": "alice"}); w.Header().Get("Idempotent-Replayed") != "true" {
		t.Fatal("alice got no replay")
	}
}

func TestAGETPasses(t *testing.T) {
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{Required: idempotency.RequireAll()})))
	e.GET("/orders", func(c *echo.Context) error { return c.String(200, "ok") })
	w := httptest.NewRecorder()
	e.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/orders", nil))
	if w.Code != 200 || w.Body.String() != "ok" {
		t.Fatalf("%d %q", w.Code, w.Body.String())
	}
}

func TestNoContentIsSaved(t *testing.T) {
	var count atomic.Int64
	e := newEcho()
	e.Use(echoidem.New(options(echoidem.Options{})))
	e.POST("/orders", func(c *echo.Context) error { count.Add(1); return c.NoContent(http.StatusNoContent) })
	post(e, nil)
	retry := post(e, nil)
	if retry.Code != 204 || retry.Header().Get("Idempotent-Replayed") != "true" || count.Load() != 1 {
		t.Fatalf("retry %d", retry.Code)
	}
}

func TestTheResponseOfEchoSeesTheStatus(t *testing.T) {
	var status int
	e := newEcho()
	e.Use(func(next echo.HandlerFunc) echo.HandlerFunc {
		return func(c *echo.Context) error {
			err := next(c)
			if r, unwrapErr := echo.UnwrapResponse(c.Response()); unwrapErr == nil {
				status = r.Status
			}
			return err
		}
	})
	e.Use(echoidem.New(options(echoidem.Options{})))
	var count atomic.Int64
	e.POST("/orders", orders(&count, 201))
	post(e, nil)
	if status != 201 {
		t.Fatalf("a logger middleware sees the status %d, want 201", status)
	}
	post(e, nil)
	if status != 201 {
		t.Fatalf("a logger middleware sees the status %d of the replay, want 201", status)
	}
}
