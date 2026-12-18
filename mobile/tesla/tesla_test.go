package stromtesla

import (
	"context"
	"crypto/ecdsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/teslamotors/vehicle-command/pkg/protocol"
)

type answer struct {
	OK    bool            `json:"ok"`
	Error string          `json:"error"`
	Data  json.RawMessage `json:"data"`
}

func read(t *testing.T, s string) answer {
	t.Helper()
	var a answer
	if err := json.Unmarshal([]byte(s), &a); err != nil {
		t.Fatalf("not JSON: %s", s)
	}
	return a
}

func TestKeys(t *testing.T) {
	a := read(t, NewKey())
	var k struct{ Private, Public string }
	if !a.OK || json.Unmarshal(a.Data, &k) != nil || len(k.Private) != 64 {
		t.Fatalf("NewKey: %+v", a)
	}
	block, _ := pem.Decode([]byte(k.Public))
	pub, err := x509.ParsePKIXPublicKey(block.Bytes)
	if err != nil {
		t.Fatal(err)
	}
	if p, ok := pub.(*ecdsa.PublicKey); !ok || p.Curve.Params().Name != "P-256" {
		t.Fatalf("not P-256: %T", pub)
	}
	// The same public key comes back from the stored private part.
	b := read(t, PublicKey(k.Private))
	var again string
	json.Unmarshal(b.Data, &again)
	if !b.OK || again != k.Public {
		t.Fatalf("PublicKey differs:\n%s\n%s", again, k.Public)
	}
	if read(t, PublicKey("zz")).OK || read(t, PublicKey(strings.Repeat("0", 64))).OK {
		t.Fatal("bad keys accepted")
	}
}

func TestSignInURL(t *testing.T) {
	u, err := url.Parse(SignInURL("cid", "https://me.github.io/strom/callback.html", "st"))
	if err != nil {
		t.Fatal(err)
	}
	q := u.Query()
	if u.Host != "auth.tesla.com" || q.Get("client_id") != "cid" || q.Get("state") != "st" ||
		q.Get("redirect_uri") != "https://me.github.io/strom/callback.html" || !strings.Contains(q.Get("scope"), "vehicle_charging_cmds") {
		t.Fatalf("url: %s", u)
	}
}

func TestPlanCheckAndSchedule(t *testing.T) {
	now := time.Date(2026, 12, 6, 20, 0, 0, 0, copenhagen)
	start := time.Date(2026, 12, 7, 2, 15, 0, 0, copenhagen) // Monday
	if err := checkPlan(start, start.Add(3*time.Hour), 80, now); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		s, e  time.Time
		limit int
	}{
		{start, start.Add(time.Hour), 40},
		{start, start, 80},
		{start, start.Add(25 * time.Hour), 80},
		{now.Add(72 * time.Hour), now.Add(73 * time.Hour), 80},
	} {
		if checkPlan(c.s, c.e, c.limit, now) == nil {
			t.Fatalf("accepted %+v", c)
		}
	}
	// Times are Danish wall-clock minutes, whatever zone they come in.
	sc := schedule(start.UTC(), start.Add(3*time.Hour).UTC(), 55.6, 12.5)
	if sc.StartTime != 2*60+15 || sc.EndTime != 5*60+15 || sc.DaysOfWeek != 2 || !sc.OneTime || !sc.Enabled ||
		sc.Id != scheduleID || sc.Latitude != float32(55.6) {
		t.Fatalf("schedule: %+v", sc)
	}
	// A plan outside the limits is refused before anything is sent.
	a := read(t, SendPlan("tok", "5YJ3E1EA7KF000000", strings.Repeat("1", 64), now.Unix(), now.Add(time.Hour).Unix(), 30))
	if a.OK || !strings.Contains(a.Error, "limit") {
		t.Fatalf("SendPlan: %+v", a)
	}
}

func TestAlreadySet(t *testing.T) {
	if !alreadySet(&protocol.NominalError{Details: errors.New("car could not execute command: already_set")}) {
		t.Fatal("already_set should be accepted")
	}
	if alreadySet(errors.New("car could not execute command: not_charging")) || alreadySet(nil) {
		t.Fatal("other answers are real errors")
	}
}

// TestWakeOnce: one wake_up, then reads of the car's state until it is online.
func TestWakeOnce(t *testing.T) {
	var wakes, reads int
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == "POST" && r.URL.Path == "/api/1/vehicles/VIN1/wake_up":
			wakes++
			w.Write([]byte(`{"response":{"state":"asleep"}}`))
		case r.Method == "GET" && r.URL.Path == "/api/1/vehicles/VIN1":
			reads++
			state := "asleep"
			if reads == 3 {
				state = "online"
			}
			w.Write([]byte(`{"response":{"state":"` + state + `"}}`))
		default:
			http.Error(w, "unexpected "+r.Method+" "+r.URL.Path, 400)
		}
	}))
	defer srv.Close()
	old, oldPause := fleetAPI, wakePause
	fleetAPI, wakePause = srv.URL, time.Millisecond
	defer func() { fleetAPI, wakePause = old, oldPause }()
	if err := wake(context.Background(), "token", "VIN1"); err != nil {
		t.Fatal(err)
	}
	if wakes != 1 || reads != 3 {
		t.Fatalf("wakes %d, reads %d; want 1 and 3", wakes, reads)
	}
}
