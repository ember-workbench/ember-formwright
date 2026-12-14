// Package ginidem is the idempotency middleware for Gin. Each POST and PATCH with an
// Idempotency-Key runs the handler one time; a retry gets the saved response.
//
//	r := gin.New()
//	r.Use(gin.Recovery(), ginidem.New(ginidem.Options{
//		Store:    idempotency.NewMemoryStore(),
//		Required: idempotency.RequirePaths("/payments"),
//	}))
package ginidem

import (
	"log/slog"
	"net/http"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
)

// Options are the options of [New]. They are the options of [idempotency.Options], with a
// Scope that reads the Gin context.
type Options struct {
	// Store keeps the records. It is required.
	Store idempotency.Store
	// Scope returns the principal of a request, for example c.GetString("userID"). The
	// default is the user that gin.BasicAuth sets (gin.AuthUserKey). With no value, the scope
	// is a hash of the Authorization header, else "anonymous".
	Scope func(c *gin.Context) string
	// Methods are the methods to protect. The default is POST and PATCH.
	Methods []string
	// Required tells which requests need a key. The default is none.
	Required idempotency.Requirement
	// TTL is how long a completed record stays. The default is 24 hours.
	TTL time.Duration
	// LockTimeout is how long an in-flight record stays. The default is 60 seconds.
	LockTimeout time.Duration
	// SaveServerErrors saves a 5xx response too. The default is false.
	SaveServerErrors bool
	// MaxBodyBytes is the largest request body with protection. The default is 10 MiB.
	MaxBodyBytes int64
	// MaxResponseBytes is the largest response body that a record keeps. The default is 1 MiB.
	MaxResponseBytes int64
	// SaveHeaders are more response headers to keep.
	SaveHeaders []string
	// OnEvent gets each event. The default writes one debug line to Logger for each event,
	// and a warning for too-large and anonymous-scope.
	OnEvent func(idempotency.Event)
	// Logger gets the default event lines and the errors of the store. The default is
	// [slog.Default].
	Logger *slog.Logger
}

func defaultScope(c *gin.Context) string {
	return c.GetString(gin.AuthUserKey)
}

// New returns the middleware. Put gin.Recovery in front of it: a panic of the handler
// releases the record and goes on to gin.Recovery, which answers 500. It panics when Store is
// nil.
func New(options Options) gin.HandlerFunc {
	engine := idempotency.NewEngine(idempotency.Options{
		Store:            options.Store,
		Methods:          options.Methods,
		Required:         options.Required,
		TTL:              options.TTL,
		LockTimeout:      options.LockTimeout,
		SaveServerErrors: options.SaveServerErrors,
		MaxBodyBytes:     options.MaxBodyBytes,
		MaxResponseBytes: options.MaxResponseBytes,
		SaveHeaders:      options.SaveHeaders,
		OnEvent:          options.OnEvent,
		Logger:           options.Logger,
	})
	scope := options.Scope
	if scope == nil {
		scope = defaultScope
	}
	return func(c *gin.Context) {
		request := idempotency.NewRequest(c.Request, func() string { return scope(c) })
		decision, err := engine.Begin(c.Request.Context(), request)
		if err != nil {
			engine.LogError("the request has no protection", err, nil)
			_ = c.AbortWithError(http.StatusInternalServerError, err)
			return
		}
		switch decision.Action {
		case idempotency.Pass:
			c.Next()
		case idempotency.Respond:
			idempotency.WriteResponse(c.Writer, decision.Response)
			c.Writer.WriteHeaderNow()
			c.Abort()
		case idempotency.Proceed:
			original := c.Writer
			defer func() { c.Writer = original }()
			_ = idempotency.ServeProceed(c.Request.Context(), engine, decision.Ticket, original, func(w http.ResponseWriter) error {
				c.Writer = &writer{ResponseWriter: original, recorder: w.(*idempotency.Recorder), status: http.StatusOK, size: -1}
				c.Next()
				c.Writer.WriteHeaderNow()
				return nil
			})
			original.WriteHeaderNow()
		}
	}
}

// writer is the gin.ResponseWriter of a claimed request. It keeps the Gin rules for the
// status: the last status before the first byte of the body wins.
type writer struct {
	gin.ResponseWriter
	recorder *idempotency.Recorder
	status   int
	size     int
}

func (w *writer) Header() http.Header { return w.recorder.Header() }

func (w *writer) WriteHeader(code int) {
	if code > 0 && !w.Written() {
		w.status = code
	}
}

func (w *writer) WriteHeaderNow() {
	if !w.Written() {
		w.size = 0
		w.recorder.WriteHeader(w.status)
	}
}

func (w *writer) Write(data []byte) (int, error) {
	w.WriteHeaderNow()
	n, err := w.recorder.Write(data)
	w.size += n
	return n, err
}

func (w *writer) WriteString(s string) (int, error) { return w.Write([]byte(s)) }

func (w *writer) Status() int { return w.status }

func (w *writer) Size() int { return w.size }

func (w *writer) Written() bool { return w.size != -1 }

func (w *writer) Flush() {
	w.WriteHeaderNow()
	w.recorder.Flush()
}

func (w *writer) Unwrap() http.ResponseWriter { return w.recorder }
