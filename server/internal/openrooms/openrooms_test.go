package openrooms

import (
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"

	"github.com/SimonZhang04/chain-of-command/server/internal/room"
)

type fakeChecker struct{ got []room.RoomQuery }

func (f *fakeChecker) OpenRooms(q []room.RoomQuery) []string {
	f.got = q
	return []string{"KXQT"}
}

func serve(t *testing.T, body string) (*httptest.ResponseRecorder, *fakeChecker) {
	t.Helper()
	gin.SetMode(gin.TestMode)
	r := gin.New()
	checker := &fakeChecker{}
	Register(r, checker)
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, Path, strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(rec, req)
	return rec, checker
}

func TestOpenRooms(t *testing.T) {
	rec, checker := serve(t, `{"rooms":[{"code":"KXQT","sessionToken":"s1"},{"code":"MBRZ"}]}`)
	if rec.Code != http.StatusOK || rec.Body.String() != `{"open":["KXQT"]}` {
		t.Fatalf("got %d %s", rec.Code, rec.Body)
	}
	want := []room.RoomQuery{{Code: "KXQT", SessionToken: "s1"}, {Code: "MBRZ"}}
	if !reflect.DeepEqual(checker.got, want) {
		t.Fatalf("queries = %+v, want %+v", checker.got, want)
	}
}

func TestBadRequests(t *testing.T) {
	tooMany := `{"rooms":[` + strings.TrimSuffix(strings.Repeat(`{"code":"KXQT"},`, MaxQueries+1), ",") + `]}`
	for name, body := range map[string]string{
		"not json":  `nope`,
		"too many":  tooMany,
		"too large": `{"rooms":[{"code":"` + strings.Repeat("A", maxBodyBytes) + `"}]}`,
	} {
		if rec, _ := serve(t, body); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status %d, want 400", name, rec.Code)
		}
	}
}
