// fw2 measures FW-2 of the plan for the Go middlewares: one multipart/form-data POST of
// 10 MiB through the middleware, with a key and with no key. Run one framework and one mode
// in each process, so that the peak memory (max RSS) is of that case only:
//
//	go run ./internal/fw2 -framework nethttp -key=true
//	go run ./internal/fw2 -framework gin -key=false
//
// The handler parses the form, as an app does, and checks the size of the file part. So the
// numbers include the read of the body by the middleware, the SHA-256 of each part, the claim
// and the save in the memory store, and the second read by the handler.
package main

import (
	"bytes"
	"crypto/rand"
	"flag"
	"fmt"
	"io"
	"log"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"runtime"
	"sort"
	"syscall"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/labstack/echo/v5"

	"github.com/ember-workbench/ember-formwright/go/idempotency"
	echoidem "github.com/ember-workbench/ember-formwright/go/idempotency/echo"
	ginidem "github.com/ember-workbench/ember-formwright/go/idempotency/gin"
)

func main() {
	framework := flag.String("framework", "nethttp", "nethttp, gin or echo")
	withKey := flag.Bool("key", true, "send an Idempotency-Key")
	runs := flag.Int("n", 20, "the number of measured requests")
	size := flag.Int("size", int(idempotency.DefaultMaxBodyBytes), "the size of the body in bytes")
	flag.Parse()

	body, contentType, fileSize := multipartBody(*size)
	handler := app(*framework, fileSize)
	server := httptest.NewServer(handler)
	defer server.Close()

	send := func() time.Duration {
		request, err := http.NewRequest(http.MethodPost, server.URL+"/upload", bytes.NewReader(body))
		if err != nil {
			log.Fatal(err)
		}
		request.Header.Set("Content-Type", contentType)
		if *withKey {
			request.Header.Set("Idempotency-Key", `"`+idempotency.NewToken()+`"`)
		}
		start := time.Now()
		response, err := http.DefaultClient.Do(request)
		if err != nil {
			log.Fatal(err)
		}
		_, _ = io.Copy(io.Discard, response.Body)
		_ = response.Body.Close()
		elapsed := time.Since(start)
		if response.StatusCode != http.StatusCreated {
			log.Fatalf("status %d", response.StatusCode)
		}
		return elapsed
	}
	for range 3 {
		send()
	}
	var before runtime.MemStats
	runtime.ReadMemStats(&before)
	times := make([]time.Duration, 0, *runs)
	for range *runs {
		times = append(times, send())
	}
	var after runtime.MemStats
	runtime.ReadMemStats(&after)
	sort.Slice(times, func(i, j int) bool { return times[i] < times[j] })
	var usage syscall.Rusage
	_ = syscall.Getrusage(syscall.RUSAGE_SELF, &usage)
	fmt.Printf("%-8s key=%-5v body=%d B  median %6.2f ms  p95 %6.2f ms  allocated %6.1f MiB/request  max RSS %6.1f MiB\n",
		*framework, *withKey, len(body),
		ms(times[len(times)/2]), ms(times[len(times)*95/100]),
		float64(after.TotalAlloc-before.TotalAlloc)/float64(*runs)/(1<<20),
		float64(usage.Maxrss)/1024)
}

func ms(d time.Duration) float64 { return float64(d.Microseconds()) / 1000 }

// multipartBody returns a body of exactly size bytes: one text field and one file of random
// bytes.
func multipartBody(size int) ([]byte, string, int) {
	build := func(fileSize int) ([]byte, string) {
		var buffer bytes.Buffer
		writer := multipart.NewWriter(&buffer)
		_ = writer.SetBoundary("----FormBoundaryFW2xxxxxxxxxxxxx")
		_ = writer.WriteField("sku", "TBL-OAK-180")
		part, _ := writer.CreateFormFile("file", "upload.bin")
		data := make([]byte, fileSize)
		_, _ = rand.Read(data)
		_, _ = part.Write(data)
		_ = writer.Close()
		return buffer.Bytes(), writer.FormDataContentType()
	}
	empty, _ := build(0)
	fileSize := size - len(empty)
	body, contentType := build(fileSize)
	if len(body) != size {
		log.Fatalf("body %d bytes, want %d", len(body), size)
	}
	return body, contentType, fileSize
}

func app(framework string, fileSize int) http.Handler {
	store := idempotency.NewMemoryStore()
	quiet := func(idempotency.Event) {}
	check := func(form *multipart.Form, err error) int {
		if err != nil {
			log.Fatal(err)
		}
		if got := form.File["file"][0].Size; got != int64(fileSize) {
			log.Fatalf("the handler got a file of %d bytes, want %d", got, fileSize)
		}
		_ = form.RemoveAll()
		return http.StatusCreated
	}
	switch framework {
	case "nethttp":
		next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			err := r.ParseMultipartForm(32 << 20)
			w.WriteHeader(check(r.MultipartForm, err))
		})
		return idempotency.Middleware(idempotency.Options{Store: store, OnEvent: quiet})(next)
	case "gin":
		gin.SetMode(gin.ReleaseMode)
		r := gin.New()
		r.Use(ginidem.New(ginidem.Options{Store: store, OnEvent: quiet}))
		r.POST("/upload", func(c *gin.Context) {
			form, err := c.MultipartForm()
			c.Status(check(form, err))
		})
		return r
	case "echo":
		e := echo.New()
		e.Use(echoidem.New(echoidem.Options{Store: store, OnEvent: quiet}))
		e.POST("/upload", func(c *echo.Context) error {
			form, err := c.MultipartForm()
			return c.NoContent(check(form, err))
		})
		return e
	default:
		log.Fatalf("no framework %s", framework)
		return nil
	}
}
