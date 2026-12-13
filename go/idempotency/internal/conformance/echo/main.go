// The conformance app on Echo v5, for pnpm conformance (servers.d/echo.json):
//
//	FW_IDEM_PROFILE=default go run ./internal/conformance/echo -port 4363
package main

import (
	"errors"
	"log"
	"net/http"

	"github.com/labstack/echo/v5"
	"github.com/labstack/echo/v5/middleware"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	echoidem "github.com/ember-workbench/ember-formwright/go/idempotency/echo"
	"github.com/ember-workbench/ember-formwright/go/idempotency/internal/conformance"
)

func main() {
	address, options, err := conformance.Setup(4363)
	if err != nil {
		log.Fatal(err)
	}
	counts := &conformance.Counts{}
	e := echo.New()
	e.Use(middleware.Recover(), echoidem.New(echoidem.Options{
		Store:            options.Store,
		Scope:            func(c *echo.Context) string { return c.Request().Header.Get("X-User") },
		Methods:          options.Methods,
		Required:         options.Required,
		TTL:              options.TTL,
		LockTimeout:      options.LockTimeout,
		SaveServerErrors: options.SaveServerErrors,
		MaxBodyBytes:     options.MaxBodyBytes,
		MaxResponseBytes: options.MaxResponseBytes,
		SaveHeaders:      options.SaveHeaders,
		Logger:           e.Logger,
	}))
	e.Any("/*", func(c *echo.Context) error {
		path, _ := idempotency.PathAndTarget(c.Request())
		switch path {
		case conformance.HealthPath:
			return c.String(http.StatusOK, "ok")
		case conformance.CountPath:
			return c.Blob(http.StatusOK, "application/json", counts.CountOf(c.Request()))
		}
		status, headers, body, throw, err := counts.Answer(c.Request())
		if err != nil {
			return echo.NewHTTPError(http.StatusBadRequest, err.Error())
		}
		if throw {
			return errors.New("X-Respond-Throw")
		}
		for name, values := range headers {
			for _, value := range values {
				c.Response().Header().Add(name, value)
			}
		}
		return c.Blob(status, "application/json", body)
	})
	log.Fatal(conformance.Serve("Echo v5", address, e))
}
