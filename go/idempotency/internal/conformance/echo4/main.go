// The conformance app on Echo v4, for pnpm conformance (servers.d/echo4.json):
//
//	FW_IDEM_PROFILE=default go run ./internal/conformance/echo4 -port 4364
package main

import (
	"errors"
	"log"
	"net/http"

	"github.com/labstack/echo/v4"
	"github.com/labstack/echo/v4/middleware"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	echoidem "github.com/ember-workbench/ember-formwright/go/idempotency/echo4"
	"github.com/ember-workbench/ember-formwright/go/idempotency/internal/conformance"
)

func main() {
	address, options, err := conformance.Setup(4364)
	if err != nil {
		log.Fatal(err)
	}
	counts := &conformance.Counts{}
	e := echo.New()
	e.HideBanner = true
	e.Use(middleware.Recover(), echoidem.New(echoidem.Options{
		Store:            options.Store,
		Scope:            func(c echo.Context) string { return c.Request().Header.Get("X-User") },
		Methods:          options.Methods,
		Required:         options.Required,
		TTL:              options.TTL,
		LockTimeout:      options.LockTimeout,
		SaveServerErrors: options.SaveServerErrors,
		MaxBodyBytes:     options.MaxBodyBytes,
		MaxResponseBytes: options.MaxResponseBytes,
		SaveHeaders:      options.SaveHeaders,
	}))
	e.Any("/*", func(c echo.Context) error {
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
	log.Fatal(conformance.Serve("Echo v4", address, e))
}
