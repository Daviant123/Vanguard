package main

import (
	"crypto/sha256"
	"encoding/hex"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// A small panel with the real page and guard; every handler records that it ran.
func guardedPanel(t *testing.T) (http.Handler, *[]string) {
	t.Helper()
	ran := &[]string{}
	web, _ := fs.Sub(webFS, "web")
	mux := http.NewServeMux()
	mux.Handle("/", pageHandler(web))
	for _, p := range []string{"/api/state", "/api/send", "/api/quit", "/api/leader", "/api/setup", "/api/profiles"} {
		p := p
		mux.HandleFunc(p, func(w http.ResponseWriter, r *http.Request) { *ran = append(*ran, p); w.WriteHeader(204) })
	}
	return guardPanel(mux), ran
}

func panelReq(method, path, body string) *http.Request {
	r := httptest.NewRequest(method, "http://"+httpAddr+path, strings.NewReader(body))
	r.Host = httpAddr
	return r
}

func ownRequest(path string) *http.Request { // what the panel page's fetch wrapper sends
	r := panelReq("POST", path, `{"target":"*","command":"stop"}`)
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set(tokenHeader, panelToken)
	r.Header.Set("Origin", "http://"+httpAddr)
	r.Header.Set("Sec-Fetch-Site", "same-origin")
	return r
}

func TestCrossSiteRequestsRefused(t *testing.T) {
	srv, ran := guardedPanel(t)
	evil := map[string]*http.Request{}
	// 1. a link / image on another site: plain GET, no token
	evil["plain GET quit"] = panelReq("GET", "/api/quit", "")
	evil["plain GET setup"] = panelReq("GET", "/api/setup?leader=X", "")
	g := panelReq("GET", "/api/leader?name=X", "")
	g.Header.Set("Sec-Fetch-Site", "cross-site")
	evil["cross-site GET leader"] = g
	// 2. a form / fetch from another site with text/plain (no CORS preflight), even with a guessed token
	p := panelReq("POST", "/api/send", `{"target":"*","command":"stop"}`)
	p.Header.Set("Content-Type", "text/plain")
	p.Header.Set("Origin", "https://evil.example")
	evil["text/plain POST send"] = p
	// 3. JSON from another origin carrying the real token (it must still be refused by Origin)
	j := ownRequest("/api/send")
	j.Header.Set("Origin", "https://evil.example")
	j.Header.Set("Sec-Fetch-Site", "cross-site")
	evil["cross-origin JSON with token"] = j
	// 4. JSON POST without the token / with a wrong one
	n := ownRequest("/api/send")
	n.Header.Del(tokenHeader)
	evil["no token"] = n
	b := ownRequest("/api/quit")
	b.Header.Set(tokenHeader, "0123456789")
	evil["wrong token"] = b
	// 5. DNS rebinding: a different host name pointing at 127.0.0.1
	d := ownRequest("/api/send")
	d.Host = "evil.example:" + panelPort()
	evil["rebinding host"] = d
	h := panelReq("GET", "/api/state", "")
	h.Host = "evil.example:" + panelPort()
	evil["rebinding host reads state"] = h
	// 6. right token but not JSON
	x := ownRequest("/api/send")
	x.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	evil["form POST with token"] = x

	for name, r := range evil {
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, r)
		if rec.Code < 400 {
			t.Errorf("%s: should be refused, got %d", name, rec.Code)
		}
	}
	if len(*ran) != 0 {
		t.Errorf("no refused request may reach a handler, ran %v", *ran)
	}
	// a stale token (the app restarted) tells the page to reload itself
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, evil["wrong token"])
	if rec.Header().Get(reloadHeader) == "" {
		t.Error("an old token should answer with the reload hint")
	}
}

func TestPanelOwnRequestsWork(t *testing.T) {
	srv, ran := guardedPanel(t)
	for _, p := range []string{"/api/send", "/api/quit", "/api/leader?name=A", "/api/setup?leader=A", "/api/profiles?do=list", "/api/state?since=0"} {
		rec := httptest.NewRecorder()
		srv.ServeHTTP(rec, ownRequest(p))
		if rec.Code != 204 {
			t.Errorf("the panel's own %s should work, got %d %s", p, rec.Code, rec.Body.String())
		}
	}
	if len(*ran) != 6 {
		t.Errorf("all six should reach their handlers, ran %v", *ran)
	}
	// localhost works too, and a typed address (no Origin, Sec-Fetch-Site none)
	r := ownRequest("/api/send")
	r.Host, _ = strings.CutPrefix(r.Host, "127.0.0.1")
	r.Host = "localhost" + r.Host
	r.Header.Set("Origin", "http://localhost:"+panelPort())
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, r)
	if rec.Code != 204 {
		t.Errorf("opened as localhost: should work, got %d", rec.Code)
	}
	// reading the state with a plain GET still works (an old window finds the new version and reloads)
	s := panelReq("GET", "/api/state?since=0", "")
	s.Header.Set("Sec-Fetch-Site", "same-origin")
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, s)
	if rec.Code != 204 {
		t.Errorf("GET /api/state from the panel should work, got %d", rec.Code)
	}
	// the page itself: served with this launch's token in place of the placeholder, never cached
	for _, path := range []string{"/", "/index.html"} {
		pg := panelReq("GET", path, "")
		pg.Header.Set("Sec-Fetch-Site", "none")
		rec = httptest.NewRecorder()
		srv.ServeHTTP(rec, pg)
		body := rec.Body.String()
		if rec.Code != 200 || !strings.Contains(body, `const VG_TOKEN = "`+panelToken+`"`) || strings.Contains(body, tokenPlaceholder) {
			t.Errorf("%s should carry the token (code %d)", path, rec.Code)
		}
		if rec.Header().Get("Cache-Control") != "no-store" {
			t.Errorf("%s must not be cached (an old token)", path)
		}
	}
	// other files are served as before
	rec = httptest.NewRecorder()
	srv.ServeHTTP(rec, panelReq("GET", "/whatsnew.json", ""))
	if rec.Code != 200 {
		t.Errorf("whatsnew.json should still be served, got %d", rec.Code)
	}
}

// The page sends every /api/ call through the token wrapper (one block at the top of its script).
func TestPageWrapsEveryAPICall(t *testing.T) {
	b, _ := webFS.ReadFile("web/index.html")
	page := string(b)
	for _, want := range []string{`const VG_TOKEN = "` + tokenPlaceholder + `"`, `"X-Vanguard-Token": VG_TOKEN`,
		`{method: "POST"}`, `"Content-Type": "application/json"`, `"X-Vanguard-Reload"`} {
		if !strings.Contains(page, want) {
			t.Errorf("index.html is missing %q", want)
		}
	}
	if strings.Index(page, "window.fetch = ") > strings.Index(page, "fetch(\"/api/") {
		t.Error("the wrapper must come before the first API call")
	}
	if strings.Contains(page, "XMLHttpRequest") || strings.Contains(page, "sendBeacon") || strings.Contains(page, "EventSource") {
		t.Error("API calls must go through fetch (the wrapper adds the token)")
	}
	if newToken() == newToken() || len(panelToken) < 32 {
		t.Error("the token must be long and new each launch")
	}
}

func TestUpdateRefusesBadHash(t *testing.T) {
	exe := append([]byte(programMagic), make([]byte, 1<<20)...)
	sum := sha256.Sum256(exe)
	good := hex.EncodeToString(sum[:])
	name := strings.ReplaceAll(updateAsset, "%20", " ")
	checksums := ""
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/checksums.txt":
			if checksums == "" {
				http.NotFound(w, r)
				return
			}
			w.Write([]byte(checksums))
		case "/" + name:
			w.Write(exe)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	saved := updateBase
	defer func() { updateBase = saved }()
	updateBase = srv.URL + "/"

	if _, err := downloadUpdate(); err == nil {
		t.Error("no checksums.txt: the update must be refused")
	}
	checksums = strings.Repeat("ab", 32) + "  " + name + "\n"
	if _, err := downloadUpdate(); err == nil || !strings.Contains(err.Error(), "checksum") {
		t.Errorf("a wrong hash must be refused, got %v", err)
	}
	checksums = good + "  some other file\n"
	if _, err := downloadUpdate(); err == nil {
		t.Error("a checksum for another file must not count")
	}
	checksums = strings.Repeat("0", 64) + "  other.exe\n" + strings.ToUpper(good) + "  " + name + "\n"
	if data, err := downloadUpdate(); err != nil || len(data) != len(exe) {
		t.Errorf("the right hash should be accepted, got %v", err)
	}
	// installUpdate stops before touching the running program when the hash is wrong
	checksums = strings.Repeat("cd", 32) + "  " + name + "\n"
	if _, err := installUpdate("9.9.9"); err == nil {
		t.Error("installUpdate must refuse a bad hash")
	}
}
