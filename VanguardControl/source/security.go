// Panel safety (Phase 2 item 2.9): only the panel's own window can command the bot.
//
// Before, any web page open in a browser on the PC could call http://127.0.0.1:47001/api/... (quit the app, set
// a leader, send //vg commands) - a plain link or image was enough. Now every request is checked:
//   - Host must be 127.0.0.1 or localhost on the panel's port (stops "DNS rebinding" tricks),
//   - a browser Origin / Sec-Fetch-Site from another site is refused,
//   - every /api/ call must be a POST with a JSON body type and carry this launch's secret token. The token is put
//     into the panel page itself when the app serves it (index.html: VG_TOKEN), so only that page knows it.
// The one exception is reading /api/state with GET (it changes nothing): an open window from before an update
// still sees the new version there and reloads itself, picking up the new token.
// Nothing outside the panel page calls this API (checked 2026-12-14: no hotkeys, bookmarks, scripts or addons do;
// the addon talks to the app over UDP 47000, which this doesn't touch).
package main

import (
	"bytes"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"io/fs"
	"mime"
	"net"
	"net/http"
	"strings"
)

const (
	tokenHeader      = "X-Vanguard-Token"
	tokenPlaceholder = "__VG_TOKEN__" // in web/index.html; replaced with the token when the page is served
	reloadHeader     = "X-Vanguard-Reload"
)

// panelToken is new every time the app starts.
var panelToken = newToken()

func newToken() string {
	b := make([]byte, 24)
	if _, err := rand.Read(b); err != nil {
		panic("no random numbers for the panel token: " + err.Error())
	}
	return hex.EncodeToString(b)
}

func panelPort() string {
	_, p, _ := net.SplitHostPort(httpAddr)
	return p
}

// allowedHost: the Host header names this PC on the panel's port.
func allowedHost(host string) bool {
	h, p, err := net.SplitHostPort(host)
	if err != nil {
		return false
	}
	return p == panelPort() && (h == "127.0.0.1" || strings.EqualFold(h, "localhost"))
}

// allowedOrigin: the panel page itself (opened as 127.0.0.1 or localhost).
func allowedOrigin(origin string) bool {
	return origin == "http://127.0.0.1:"+panelPort() || strings.EqualFold(origin, "http://localhost:"+panelPort())
}

func isJSON(r *http.Request) bool {
	mt, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	return err == nil && mt == "application/json"
}

// guardPanel wraps every request (the page, its files and the API).
func guardPanel(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !allowedHost(r.Host) {
			http.Error(w, "refused: wrong host", http.StatusForbidden)
			return
		}
		if o := r.Header.Get("Origin"); o != "" && !allowedOrigin(o) {
			http.Error(w, "refused: request from another site", http.StatusForbidden)
			return
		}
		if s := r.Header.Get("Sec-Fetch-Site"); s == "cross-site" || s == "same-site" {
			http.Error(w, "refused: request from another site", http.StatusForbidden)
			return
		}
		if strings.HasPrefix(r.URL.Path, "/api/") && !(r.URL.Path == "/api/state" && r.Method == http.MethodGet) {
			if r.Method != http.MethodPost {
				http.Error(w, "POST only", http.StatusMethodNotAllowed)
				return
			}
			if !isJSON(r) {
				http.Error(w, "JSON only", http.StatusUnsupportedMediaType)
				return
			}
			if subtle.ConstantTimeCompare([]byte(r.Header.Get(tokenHeader)), []byte(panelToken)) != 1 {
				w.Header().Set(reloadHeader, "1") // an old window (the app restarted): the page reloads itself
				http.Error(w, "refused: missing or old token (reload the panel)", http.StatusForbidden)
				return
			}
		}
		next.ServeHTTP(w, r)
	})
}

// pageHandler serves the panel: index.html with this launch's token in it, everything else as files.
func pageHandler(web fs.FS) http.Handler {
	files := http.FileServer(http.FS(web))
	page, _ := fs.ReadFile(web, "index.html")
	page = bytes.Replace(page, []byte(tokenPlaceholder), []byte(panelToken), 1)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/" || r.URL.Path == "/index.html" {
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			w.Header().Set("Cache-Control", "no-store") // never an old copy with an old token
			w.Write(page)
			return
		}
		files.ServeHTTP(w, r)
	})
}
