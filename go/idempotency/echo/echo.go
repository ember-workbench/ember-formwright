// Package echoidem is the idempotency middleware for Echo v5. Each POST and PATCH with an
// Idempotency-Key runs the handler one time; a retry gets the saved response. The package
// echo4 has the same middleware for Echo v4.
//
//	e := echo.New()
//	e.Use(middleware.Recover(), echoidem.New(echoidem.Options{
//		Store:    idempotency.NewMemoryStore(),
//		Required: idempotency.RequirePaths("/payments"),
//		Logger:   e.Logger,
//	}))
package echoidem

import (
	"log/slog"
	"net/http"
	"time"

	"github.com/labstack/echo/v5"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
)

// Options are the options of [New]. They are the options of [idempotency.Options], with a
// Scope that reads the Echo context.
type Options struct {
	// Store keeps the records. It is required.
	Store idempotency.Store
	// Scope returns the principal of a request, for example the id of the user that an
	// authentication middleware put in the context. With no value, the scope is a hash of the
	// Authorization header, else "anonymous".
	Scope func(c *echo.Context) string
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
	// Logger gets the default event lines and the errors of the store. Give e.Logger to use
	// the logger of Echo. The default is [slog.Default].
	Logger *slog.Logger
}

// New returns the middleware. A handler that returns an error or panics releases the record,
// and the error goes on to the HTTP error handler of Echo. So a retry runs the handler again.
// Write a response that a retry must get, for example a 422, with c.JSON. It panics when
// Store is nil.
func New(options Options) echo.MiddlewareFunc {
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
	return func(next echo.HandlerFunc) echo.HandlerFunc {
		return func(c *echo.Context) error {
			var user func() string
			if scope != nil {
				user = func() string { return scope(c) }
			}
			r := c.Request()
			decision, err := engine.Begin(r.Context(), idempotency.NewRequest(r, user))
			if err != nil {
				engine.LogError("the request has no protection", err, nil)
				return err
			}
			switch decision.Action {
			case idempotency.Respond:
				idempotency.WriteResponse(c.Response(), decision.Response)
				return nil
			case idempotency.Proceed:
				original := c.Response()
				defer c.SetResponse(original)
				return idempotency.ServeProceed(r.Context(), engine, decision.Ticket, original, func(w http.ResponseWriter) error {
					c.SetResponse(w)
					err := next(c)
					c.SetResponse(original)
					return err
				})
			default:
				return next(c)
			}
		}
	}
}
