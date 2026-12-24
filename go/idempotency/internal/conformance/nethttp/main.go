// The conformance app on net/http, for pnpm conformance (servers.d/nethttp*.json):
//
//	FW_IDEM_PROFILE=default go run ./internal/conformance/nethttp -port 4361 -store memory
//
// -store redis reads FW_IDEM_REDIS_URL, and -store sql reads FW_IDEM_POSTGRES_URL.
package main

import (
	"io"
	"log"
	"net/http"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	"github.com/ember-workbench/ember-formwright/go/idempotency/internal/conformance"
)

func main() {
	address, options, err := conformance.Setup(4361)
	if err != nil {
		log.Fatal(err)
	}
	options.Scope = conformance.User
	app := recoverer(idempotency.Middleware(options)(handler(&conformance.Counts{})))
	log.Fatal(conformance.Serve("net/http", address, app))
}

// handler is the conformance handler in plain net/http.
func handler(counts *conformance.Counts) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		path, _ := idempotency.PathAndTarget(r)
		switch path {
		case conformance.HealthPath:
			_, _ = io.WriteString(w, "ok")
			return
		case conformance.CountPath:
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write(counts.CountOf(r))
			return
		}
		status, headers, body, throw, err := counts.Answer(r)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		if throw {
			panic("X-Respond-Throw")
		}
		for name, values := range headers {
			w.Header()[name] = values
		}
		w.WriteHeader(status)
		_, _ = w.Write(body)
	})
}

// recoverer answers 500 for a panic, as the recover middleware of a router does. With no such
// middleware, net/http closes the connection.
func recoverer(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if p := recover(); p != nil {
				if p == http.ErrAbortHandler {
					panic(p)
				}
				http.Error(w, http.StatusText(http.StatusInternalServerError), http.StatusInternalServerError)
			}
		}()
		next.ServeHTTP(w, r)
	})
}
