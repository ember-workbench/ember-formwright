package idempotency

import (
	"bytes"
	"context"
	"io"
	"net/http"
	"sort"
	"strings"
	"time"
)

const recordCleanupTimeout = 5 * time.Second

// PathAndTarget returns the path and the target of a request as the client sent them: the
// path with no query string, and the path with the query string. They come from
// [http.Request.RequestURI], so a percent-encoded path stays encoded.
func PathAndTarget(r *http.Request) (path, target string) {
	target = r.RequestURI
	if !strings.HasPrefix(target, "/") {
		target = r.URL.EscapedPath()
		if r.URL.RawQuery != "" || r.URL.ForceQuery {
			target += "?" + r.URL.RawQuery
		}
	}
	path, _, _ = strings.Cut(target, "?")
	return path, target
}

// NewRequest returns the engine request of an [*http.Request]. user returns the principal of
// the request, or "" for none; the scope is then a hash of the Authorization header, else
// "anonymous". When the engine reads the body, the request gets a new Body with the same
// bytes, so the handler still reads the full body.
func NewRequest(r *http.Request, user func() string) Request {
	path, target := PathAndTarget(r)
	return Request{
		Method:        r.Method,
		Path:          path,
		Target:        target,
		Key:           strings.Join(r.Header.Values(KeyHeader), ", "),
		ContentType:   r.Header.Get("Content-Type"),
		ContentLength: r.ContentLength,
		Scope: func() string {
			principal := ""
			if user != nil {
				principal = user()
			}
			return DefaultScope(principal, r.Header.Get("Authorization"))
		},
		Body: func(limit int64) ([]byte, error) {
			if r.Body == nil || r.Body == http.NoBody {
				return []byte{}, nil
			}
			original := r.Body
			body, err := readLimited(original, limit, r.ContentLength)
			if err != nil {
				return nil, err
			}
			// A body over the limit keeps the rest of the stream for the handler.
			r.Body = &replayBody{Reader: io.MultiReader(bytes.NewReader(body), original), closer: original}
			return body, nil
		},
	}
}

// readLimited reads at most limit bytes. When the length of the body is known and under the
// limit, it makes the buffer once, so a large body is not copied while the buffer grows.
func readLimited(reader io.Reader, limit, contentLength int64) ([]byte, error) {
	if contentLength < 0 || contentLength >= limit {
		return io.ReadAll(io.LimitReader(reader, limit))
	}
	buffer := bytes.NewBuffer(make([]byte, 0, contentLength+bytes.MinRead))
	_, err := buffer.ReadFrom(io.LimitReader(reader, limit))
	return buffer.Bytes(), err
}

type replayBody struct {
	io.Reader
	closer io.Closer
}

func (b *replayBody) Close() error { return b.closer.Close() }

// HeaderList returns the headers of an [http.Header] as a list: names in lower case, sorted
// by name as net/http writes them, and each value of a repeated header in its order.
func HeaderList(h http.Header) []Header {
	names := make([]string, 0, len(h))
	for name := range h {
		names = append(names, name)
	}
	sort.Strings(names)
	list := []Header{}
	for _, name := range names {
		lower := strings.ToLower(name)
		for _, value := range h[name] {
			list = append(list, Header{Name: lower, Value: value})
		}
	}
	return list
}

// WriteResponse writes a replay or a problem. A saved header replaces a header of the same
// name that the writer has already.
func WriteResponse(w http.ResponseWriter, response SavedResponse) {
	h := w.Header()
	for _, header := range response.Headers {
		h.Del(header.Name)
	}
	for _, header := range response.Headers {
		h.Add(header.Name, header.Value)
	}
	w.WriteHeader(response.Status)
	if len(response.Body) > 0 && bodyAllowed(response.Status) {
		_, _ = w.Write(response.Body)
	}
}

func bodyAllowed(status int) bool {
	interim := status >= 100 && status < 200
	return !interim && status != http.StatusNoContent && status != http.StatusNotModified
}

// Recorder is the response writer that a middleware gives to the handler. It keeps the status
// and the body until [Recorder.Commit], so that the store has the record before the client
// gets the response. A Flush of the handler starts to stream: the Recorder then writes
// through, and keeps only the first bytes of the body.
type Recorder struct {
	w           http.ResponseWriter
	keep        int64
	status      int
	wroteHeader bool
	streaming   bool
	buffer      bytes.Buffer
	kept        []byte
	size        int64
}

// NewRecorder returns a Recorder in front of w. keep is the number of body bytes to keep when
// the Recorder streams: [Engine.MaxResponseBytes] + 1.
func NewRecorder(w http.ResponseWriter, keep int64) *Recorder {
	return &Recorder{w: w, keep: keep}
}

// Header returns the header map of the response writer.
func (r *Recorder) Header() http.Header { return r.w.Header() }

// WriteHeader keeps the status. An informational status (1xx, not 101) goes to the client at
// once.
func (r *Recorder) WriteHeader(status int) {
	if r.wroteHeader {
		return
	}
	if status >= 100 && status < 200 && status != http.StatusSwitchingProtocols {
		r.w.WriteHeader(status)
		return
	}
	r.status = status
	r.wroteHeader = true
	if r.streaming {
		r.w.WriteHeader(status)
	}
}

// Write keeps the bytes, or writes them through when the Recorder streams.
func (r *Recorder) Write(p []byte) (int, error) {
	if !r.wroteHeader {
		r.WriteHeader(http.StatusOK)
	}
	if !bodyAllowed(r.status) {
		return 0, http.ErrBodyNotAllowed
	}
	r.size += int64(len(p))
	if !r.streaming {
		return r.buffer.Write(p)
	}
	r.keepBytes(p)
	return r.w.Write(p)
}

func (r *Recorder) keepBytes(p []byte) {
	if room := r.keep - int64(len(r.kept)); room > 0 {
		r.kept = append(r.kept, p[:min(int64(len(p)), room)]...)
	}
}

// Flush starts to stream: it writes the status and the kept bytes, then flushes w.
func (r *Recorder) Flush() {
	if !r.streaming {
		r.streaming = true
		if !r.wroteHeader {
			r.status = http.StatusOK
			r.wroteHeader = true
		}
		r.w.WriteHeader(r.status)
		r.keepBytes(r.buffer.Bytes())
		if r.buffer.Len() > 0 {
			_, _ = r.w.Write(r.buffer.Bytes())
		}
		r.buffer = bytes.Buffer{}
	}
	_ = http.NewResponseController(r.w).Flush()
}

// Unwrap returns w, for [http.ResponseController].
func (r *Recorder) Unwrap() http.ResponseWriter { return r.w }

// Status returns the status of the handler: 200 when it wrote none.
func (r *Recorder) Status() int {
	if !r.wroteHeader {
		return http.StatusOK
	}
	return r.status
}

// Written reports whether the handler wrote a status or a body.
func (r *Recorder) Written() bool { return r.wroteHeader }

// Response returns the response of the handler for [Engine.Finish]: the status, each header
// and the body. When the Recorder streamed a body of more than keep bytes, the body has keep
// bytes, so the engine saves an empty body.
func (r *Recorder) Response() SavedResponse {
	body := r.buffer.Bytes()
	if r.streaming {
		body = r.kept
	}
	return SavedResponse{Status: r.Status(), Headers: HeaderList(r.Header()), Body: body}
}

// Commit writes the kept status and body to w. It does nothing when the Recorder streams.
func (r *Recorder) Commit() {
	if r.streaming {
		return
	}
	r.w.WriteHeader(r.Status())
	if r.buffer.Len() > 0 {
		_, _ = r.w.Write(r.buffer.Bytes())
	}
}

// Middleware returns a net/http middleware: each POST and PATCH with an Idempotency-Key runs
// the handler one time. It works with each router that takes a func(http.Handler)
// http.Handler, for example chi. It panics when Store is nil.
//
// A panic of the handler releases the record and goes on. net/http then closes the
// connection, so put a recover middleware in front of this one to answer 500.
func Middleware(options Options) func(http.Handler) http.Handler {
	engine := NewEngine(options)
	scope := options.Scope
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			var user func() string
			if scope != nil {
				user = func() string { return scope(r) }
			}
			decision, err := engine.Begin(r.Context(), NewRequest(r, user))
			if err != nil {
				engine.LogError("the request has no protection", err, nil)
				http.Error(w, http.StatusText(http.StatusInternalServerError), http.StatusInternalServerError)
				return
			}
			switch decision.Action {
			case Pass:
				next.ServeHTTP(w, r)
			case Respond:
				WriteResponse(w, decision.Response)
			case Proceed:
				_ = ServeProceed(r.Context(), engine, decision.Ticket, w, func(w http.ResponseWriter) error {
					next.ServeHTTP(w, r)
					return nil
				})
			}
		})
	}
}

// ServeProceed runs the handler of a claimed request with a [Recorder], then saves or releases
// the record, then writes the response. A panic of the handler releases the record and goes
// on. An error of the handler releases the record, writes what the handler wrote, and comes
// back from ServeProceed. An adapter for a router on net/http can use it.
func ServeProceed(ctx context.Context, engine *Engine, ticket *Ticket, w http.ResponseWriter, handler func(http.ResponseWriter) error) error {
	recorder := NewRecorder(w, engine.MaxResponseBytes()+1)
	finished := false
	release := func() {
		cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), recordCleanupTimeout)
		defer cancel()
		if err := engine.Abort(cleanup, ticket); err != nil {
			engine.LogError("the release failed", err, ticket)
		}
	}
	defer func() {
		if !finished {
			release()
		}
	}()
	err := handler(recorder)
	finished = true
	if err != nil {
		release()
		if recorder.Written() {
			recorder.Commit()
		}
		return err
	}
	response := recorder.Response()
	cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), recordCleanupTimeout)
	defer cancel()
	if err := engine.Finish(cleanup, ticket, response); err != nil {
		engine.LogError("the save failed", err, ticket)
	}
	recorder.Commit()
	return nil
}
