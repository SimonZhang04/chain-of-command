package joinlink

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"
)

func serve(t *testing.T, opts Options, path string) *httptest.ResponseRecorder {
	t.Helper()
	gin.SetMode(gin.TestMode)
	r := gin.New()
	Register(r, opts)
	w := httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
	return w
}

func TestAASA(t *testing.T) {
	w := serve(t, Options{AppIDs: []string{"9SLN3MCR92.com.chainofcommand.game"}}, AASAPath)
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d", w.Code)
	}
	if ct := w.Header().Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
		t.Errorf("Content-Type = %q, want application/json", ct)
	}
	var body struct {
		Applinks struct {
			Details []struct {
				AppIDs     []string            `json:"appIDs"`
				Components []map[string]string `json:"components"`
			} `json:"details"`
		} `json:"applinks"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode: %v\n%s", err, w.Body)
	}
	d := body.Applinks.Details
	if len(d) != 1 || len(d[0].AppIDs) != 1 || d[0].AppIDs[0] != "9SLN3MCR92.com.chainofcommand.game" {
		t.Fatalf("details = %+v", d)
	}
	if len(d[0].Components) != 1 || d[0].Components[0]["/"] != "/join/*" {
		t.Errorf("components = %+v", d[0].Components)
	}
}

func TestAASAWithNoAppsIsStillValid(t *testing.T) {
	w := serve(t, Options{}, AASAPath)
	if !strings.Contains(w.Body.String(), `"appIDs":[]`) {
		t.Errorf("want an empty appIDs array, got %s", w.Body)
	}
}

func TestJoinPage(t *testing.T) {
	w := serve(t, Options{DownloadURL: "https://testflight.apple.com/join/abc"}, "/join/kxqt")
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d", w.Code)
	}
	body := w.Body.String()
	for _, want := range []string{"KXQT", "Join Game", `href="chainofcommand://join/KXQT"`, "Open in app",
		`href="https://testflight.apple.com/join/abc"`} {
		if !strings.Contains(body, want) {
			t.Errorf("page missing %q", want)
		}
	}
	if ct := w.Header().Get("Content-Type"); !strings.HasPrefix(ct, "text/html") {
		t.Errorf("Content-Type = %q", ct)
	}
}

func TestJoinPageWithoutDownloadLink(t *testing.T) {
	if body := serve(t, Options{}, "/join/KXQT").Body.String(); strings.Contains(body, "Get it") {
		t.Error("page shows the download link without a download URL")
	}
}

func TestJoinPageRejectsBadCodes(t *testing.T) {
	// Wrong length, a letter outside the alphabet (O), and markup.
	for _, code := range []string{"KXQ", "KXQTT", "KXQO", "%3Cb%3E"} {
		w := serve(t, Options{}, "/join/"+code)
		if w.Code != http.StatusNotFound {
			t.Errorf("%s: status = %d, want 404", code, w.Code)
		}
		if strings.Contains(w.Body.String(), "<b>") {
			t.Errorf("%s: unescaped input in page", code)
		}
		if strings.Contains(w.Body.String(), "chainofcommand://") {
			t.Errorf("%s: app link offered for an invalid code", code)
		}
	}
}
