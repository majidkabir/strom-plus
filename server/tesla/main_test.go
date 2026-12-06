package main

import (
	"crypto/ecdsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func newTestServer(t *testing.T) *Server {
	t.Helper()
	store, err := OpenStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return &Server{store: store, base: "tesla.example.org", app: "stromplus://tesla", maxUsers: 10, created: map[string][]time.Time{}}
}

func do(s *Server, method, host, path, token, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, "https://"+host+path, strings.NewReader(body))
	r.Host = host
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	s.ServeHTTP(w, r)
	return w
}

func TestAccountFlow(t *testing.T) {
	s := newTestServer(t)
	w := do(s, "POST", "tesla.example.org", "/v1/accounts", "", "")
	if w.Code != http.StatusCreated {
		t.Fatalf("create: %d %s", w.Code, w.Body)
	}
	var st status
	if err := json.Unmarshal(w.Body.Bytes(), &st); err != nil {
		t.Fatal(err)
	}
	if !strings.HasSuffix(st.Domain, ".tesla.example.org") || st.RedirectURI != "https://"+st.Domain+"/callback" ||
		st.PairingURL != "https://www.tesla.com/_ak/"+st.Domain || st.Token == "" {
		t.Fatalf("status: %+v", st)
	}

	// The public key is served on the account's own host and is a P-256 key.
	w = do(s, "GET", st.Domain, "/.well-known/appspecific/com.tesla.3p.public-key.pem", "", "")
	block, _ := pem.Decode(w.Body.Bytes())
	if w.Code != 200 || block == nil {
		t.Fatalf("public key: %d %s", w.Code, w.Body)
	}
	pub, err := x509.ParsePKIXPublicKey(block.Bytes)
	if err != nil {
		t.Fatal(err)
	}
	if k, ok := pub.(*ecdsa.PublicKey); !ok || k.Curve.Params().Name != "P-256" {
		t.Fatalf("not a P-256 key: %T", pub)
	}

	// The private key decrypts to a 32-byte scalar.
	a, _ := s.store.Get(st.ID)
	scalar, err := s.store.open(a.PrivateKey)
	if err != nil || len(scalar) != 32 {
		t.Fatalf("private key: %v %d", err, len(scalar))
	}

	// Caddy may issue certificates for the API host and known account hosts only.
	if do(s, "GET", "x", "/ask?domain="+st.Domain, "", "").Code != 200 ||
		do(s, "GET", "x", "/ask?domain=tesla.example.org", "", "").Code != 200 ||
		do(s, "GET", "x", "/ask?domain=aaaaaaaaaa.tesla.example.org", "", "").Code != 404 ||
		do(s, "GET", "x", "/ask?domain=evil.com", "", "").Code != 404 {
		t.Fatal("ask answers wrong")
	}

	// The API needs the token.
	if do(s, "GET", "tesla.example.org", "/v1/account", "", "").Code != 401 ||
		do(s, "GET", "tesla.example.org", "/v1/account", st.ID+".wrong", "").Code != 401 {
		t.Fatal("api without a valid token")
	}
	w = do(s, "GET", "tesla.example.org", "/v1/account", st.Token, "")
	if w.Code != 200 || strings.Contains(w.Body.String(), `"token"`) {
		t.Fatalf("account: %d %s", w.Code, w.Body)
	}

	// Signing in needs the developer app first; car calls need a sign-in.
	if c := do(s, "POST", "tesla.example.org", "/v1/account/login", st.Token, "").Code; c != 409 {
		t.Fatalf("login without app: %d", c)
	}
	if c := do(s, "GET", "tesla.example.org", "/v1/vehicles", st.Token, "").Code; c != 401 {
		t.Fatalf("vehicles without sign-in: %d", c)
	}
	if c := do(s, "GET", "tesla.example.org", "/v1/vehicles/bad/charge", st.Token, "").Code; c != 404 {
		t.Fatalf("bad vin: %d", c)
	}

	// A stale or foreign OAuth callback goes back to the app with an error.
	w = do(s, "GET", st.Domain, "/callback?code=x&state=nope", "", "")
	if w.Code != 302 || !strings.HasPrefix(w.Header().Get("Location"), "stromplus://tesla/error?message=") {
		t.Fatalf("callback: %d %s", w.Code, w.Header().Get("Location"))
	}

	// Deleting removes the host too.
	if c := do(s, "DELETE", "tesla.example.org", "/v1/account", st.Token, "").Code; c != 204 {
		t.Fatalf("delete: %d", c)
	}
	if c := do(s, "GET", st.Domain, "/.well-known/appspecific/com.tesla.3p.public-key.pem", "", "").Code; c != 404 {
		t.Fatalf("key after delete: %d", c)
	}
}

func TestCreateLimit(t *testing.T) {
	s := newTestServer(t)
	for i := 0; i < 5; i++ {
		if c := do(s, "POST", "tesla.example.org", "/v1/accounts", "", "").Code; c != 201 {
			t.Fatalf("create %d: %d", i, c)
		}
	}
	if c := do(s, "POST", "tesla.example.org", "/v1/accounts", "", "").Code; c != 429 {
		t.Fatalf("sixth create from one address: %d", c)
	}
}

func TestPlanCheckAndSchedule(t *testing.T) {
	now := time.Date(2026, 12, 6, 20, 0, 0, 0, copenhagen)
	start := time.Date(2026, 12, 7, 2, 15, 0, 0, copenhagen) // Monday
	p := Plan{Start: start, End: start.Add(3 * time.Hour), Limit: 80}
	if err := p.check(now); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []Plan{
		{Start: start, End: start.Add(3 * time.Hour), Limit: 40},
		{Start: start, End: start, Limit: 80},
		{Start: start, End: start.Add(25 * time.Hour), Limit: 80},
		{Start: now.Add(72 * time.Hour), End: now.Add(73 * time.Hour), Limit: 80},
	} {
		if bad.check(now) == nil {
			t.Fatalf("accepted %+v", bad)
		}
	}
	// Times are Danish wall-clock minutes, whatever zone the app sent.
	sc := schedule(Plan{Start: start.UTC(), End: start.Add(3 * time.Hour).UTC(), Limit: 80}, 55.6, 12.5)
	if sc.StartTime != 2*60+15 || sc.EndTime != 5*60+15 || sc.DaysOfWeek != 2 || !sc.OneTime || !sc.Enabled ||
		sc.Id != scheduleID || sc.Latitude != float32(55.6) {
		t.Fatalf("schedule: %+v", sc)
	}
}
