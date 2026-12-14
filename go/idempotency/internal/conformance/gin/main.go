// The conformance app on Gin, for pnpm conformance (servers.d/gin.json):
//
//	FW_IDEM_PROFILE=default go run ./internal/conformance/gin -port 4362
package main

import (
	"log"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	ginidem "github.com/ember-workbench/ember-formwright/go/idempotency/gin"
	"github.com/ember-workbench/ember-formwright/go/idempotency/internal/conformance"
)

func main() {
	address, options, err := conformance.Setup(4362)
	if err != nil {
		log.Fatal(err)
	}
	gin.SetMode(gin.ReleaseMode)
	counts := &conformance.Counts{}
	r := gin.New()
	r.Use(gin.Recovery(), ginidem.New(ginidem.Options{
		Store:            options.Store,
		Scope:            func(c *gin.Context) string { return c.GetHeader("X-User") },
		Methods:          options.Methods,
		Required:         options.Required,
		TTL:              options.TTL,
		LockTimeout:      options.LockTimeout,
		SaveServerErrors: options.SaveServerErrors,
		MaxBodyBytes:     options.MaxBodyBytes,
		MaxResponseBytes: options.MaxResponseBytes,
		SaveHeaders:      options.SaveHeaders,
	}))
	r.Any("/*path", func(c *gin.Context) {
		path, _ := idempotency.PathAndTarget(c.Request)
		switch path {
		case conformance.HealthPath:
			c.String(http.StatusOK, "ok")
			return
		case conformance.CountPath:
			c.Data(http.StatusOK, "application/json", counts.CountOf(c.Request))
			return
		}
		status, headers, body, throw, err := counts.Answer(c.Request)
		if err != nil {
			c.String(http.StatusBadRequest, err.Error())
			return
		}
		if throw {
			panic("X-Respond-Throw")
		}
		for name, values := range headers {
			for _, value := range values {
				c.Writer.Header().Add(name, value)
			}
		}
		c.Data(status, "application/json", body)
	})
	log.Fatal(conformance.Serve("Gin", address, r))
}
