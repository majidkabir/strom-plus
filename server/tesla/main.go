// Command strom-tesla connects Strøm+ to Tesla cars through each user's own Tesla developer app.
//
// Every account gets its own key pair and its own domain, <id>.<base>, where Tesla reads the
// public key. The user creates a Tesla developer app for that domain (so Tesla bills their own
// account, which has a monthly free allowance), gives Strøm+ its client id and secret, signs in
// with Tesla and adds the key to the car. The server then reads the battery and sends signed
// charge commands (charge limit and a one-time charge schedule).
package main

import (
	"context"
	"encoding/json"
	"errors"
	"html/template"
	"log"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"
	_ "time/tzdata" // Danish time in a scratch image
)

type Server struct {
	store    *Store
	base     string // e.g. tesla.sootcase.org
	app      string // the app's URL scheme callback, stromplus://tesla
	maxUsers int

	mu      sync.Mutex
	created map[string][]time.Time // account creations per client address
}

func main() {
	base := env("TESLA_BASE_DOMAIN", "tesla.sootcase.org")
	store, err := OpenStore(env("TESLA_DATA_DIR", "/data"))
	if err != nil {
		log.Fatal(err)
	}
	s := &Server{store: store, base: base, app: "stromplus://tesla", maxUsers: 1000, created: map[string][]time.Time{}}
	addr := env("TESLA_ADDR", ":8095")
	log.Printf("strom-tesla on %s for *.%s", addr, base)
	srv := &http.Server{Addr: addr, Handler: s, ReadHeaderTimeout: 10 * time.Second}
	log.Fatal(srv.ListenAndServe())
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Referrer-Policy", "no-referrer")
	host := strings.ToLower(strings.TrimSuffix(strings.Split(r.Host, ":")[0], "."))
	switch {
	case r.URL.Path == "/healthz":
		w.Write([]byte("ok"))
	case r.URL.Path == "/ask": // Caddy on-demand TLS: only our own hosts get certificates
		s.ask(w, r)
	case host == s.base:
		s.api(w, r)
	case strings.HasSuffix(host, "."+s.base):
		s.keyHost(w, r, strings.TrimSuffix(host, "."+s.base))
	default:
		http.NotFound(w, r)
	}
}

func (s *Server) ask(w http.ResponseWriter, r *http.Request) {
	d := strings.ToLower(r.URL.Query().Get("domain"))
	if d == s.base {
		return
	}
	if id, ok := strings.CutSuffix(d, "."+s.base); ok {
		if _, err := s.store.Get(id); err == nil {
			return
		}
	}
	http.Error(w, "unknown host", http.StatusNotFound)
}

func (s *Server) domain(a *Account) string { return a.ID + "." + s.base }

func (s *Server) redirectURI(a *Account) string { return "https://" + s.domain(a) + "/callback" }

// MARK: - Per-account host: public key and OAuth callback

var page = template.Must(template.New("p").Parse(`<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Strøm+ Tesla</title>
<body style="font:17px -apple-system,system-ui,sans-serif;max-width:32rem;margin:3rem auto;padding:0 1rem">
<h1 style="font-size:1.4rem">Strøm+ for Tesla</h1><p>{{.}}</p></body></html>`))

func (s *Server) keyHost(w http.ResponseWriter, r *http.Request, id string) {
	a, err := s.store.Get(id)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	switch r.URL.Path {
	case "/.well-known/appspecific/com.tesla.3p.public-key.pem":
		w.Header().Set("Content-Type", "application/x-pem-file")
		w.Write([]byte(a.PublicPEM))
	case "/callback":
		s.callback(w, r, a)
	case "/":
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		page.Execute(w, "This address holds the key Strøm+ uses to send charging times to one person's Tesla. Strøm+ is an open source app for Danish electricity prices.")
	default:
		http.NotFound(w, r)
	}
}

func (s *Server) callback(w http.ResponseWriter, r *http.Request, a *Account) {
	q := r.URL.Query()
	back := func(ok bool, msg string) {
		u := s.app + "/connected"
		if !ok {
			u = s.app + "/error?message=" + url.QueryEscape(msg)
		}
		http.Redirect(w, r, u, http.StatusFound)
	}
	if e := q.Get("error"); e != "" {
		back(false, "Tesla: "+e)
		return
	}
	if a.State == "" || q.Get("state") != a.State || time.Now().After(a.StateExp) {
		back(false, "The sign-in took too long or came from another device. Try again.")
		return
	}
	secret, err := s.store.open(a.ClientSecret)
	if err != nil || a.ClientID == "" {
		back(false, "Add the developer app's client ID and secret first.")
		return
	}
	t, err := postToken(r.Context(), url.Values{
		"grant_type":    {"authorization_code"},
		"client_id":     {a.ClientID},
		"client_secret": {string(secret)},
		"code":          {q.Get("code")},
		"audience":      {fleetAPI},
		"redirect_uri":  {s.redirectURI(a)},
	})
	if err != nil {
		back(false, err.Error())
		return
	}
	a.State = ""
	s.keepTokens(a, t)
	if err := s.store.Save(a); err != nil {
		back(false, "Couldn't save the sign-in. Try again.")
		return
	}
	back(true, "")
}

// MARK: - API for the app

type status struct {
	ID          string `json:"id"`
	Domain      string `json:"domain"`
	Origin      string `json:"origin"`
	RedirectURI string `json:"redirect_uri"`
	PairingURL  string `json:"pairing_url"`
	HasApp      bool   `json:"has_app"`
	Registered  bool   `json:"registered"`
	SignedIn    bool   `json:"signed_in"`
	Token       string `json:"token,omitempty"` // only when the account is created
}

func (s *Server) status(a *Account) status {
	return status{ID: a.ID, Domain: s.domain(a), Origin: "https://" + s.domain(a), RedirectURI: s.redirectURI(a),
		PairingURL: "https://www.tesla.com/_ak/" + s.domain(a), HasApp: a.ClientID != "", Registered: a.Registered,
		SignedIn: len(a.Refresh) > 0}
}

var vinPattern = regexp.MustCompile(`^[A-HJ-NPR-Z0-9]{17}$`)

func (s *Server) api(w http.ResponseWriter, r *http.Request) {
	if r.Method == "POST" && r.URL.Path == "/v1/accounts" {
		s.createAccount(w, r)
		return
	}
	auth := r.Header.Get("Authorization")
	if len(auth) < 7 || !strings.EqualFold(auth[:7], "Bearer ") {
		jsonError(w, http.StatusUnauthorized, "missing token")
		return
	}
	a, err := s.store.Authenticate(strings.TrimSpace(auth[7:]))
	if err != nil {
		jsonError(w, http.StatusUnauthorized, "unknown token")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 150*time.Second)
	defer cancel()
	path := strings.TrimPrefix(r.URL.Path, "/v1/")
	switch {
	case path == "account" && r.Method == "GET":
		writeJSON(w, s.status(a))
	case path == "account" && r.Method == "DELETE":
		if err := s.store.Delete(a.ID); err != nil {
			jsonError(w, http.StatusInternalServerError, "couldn't delete")
			return
		}
		w.WriteHeader(http.StatusNoContent)
	case path == "account/app" && r.Method == "PUT":
		s.setApp(ctx, w, r, a)
	case path == "account/login" && r.Method == "POST":
		s.login(w, a)
	case path == "vehicles" && r.Method == "GET":
		v, err := s.vehicles(ctx, a)
		respond(w, v, err)
	case strings.HasPrefix(path, "vehicles/"):
		parts := strings.Split(strings.TrimPrefix(path, "vehicles/"), "/")
		if len(parts) != 2 || !vinPattern.MatchString(parts[0]) {
			http.NotFound(w, r)
			return
		}
		vin := parts[0]
		switch {
		case parts[1] == "charge" && r.Method == "GET":
			c, err := s.chargeState(ctx, a, vin)
			respond(w, c, err)
		case parts[1] == "key" && r.Method == "GET":
			ok, err := s.keyPaired(ctx, a, vin)
			respond(w, map[string]bool{"paired": ok}, err)
		case parts[1] == "plan" && r.Method == "PUT":
			var p Plan
			if err := decode(r, &p); err != nil {
				jsonError(w, http.StatusBadRequest, err.Error())
				return
			}
			if err := p.check(time.Now()); err != nil {
				jsonError(w, http.StatusBadRequest, err.Error())
				return
			}
			respond(w, map[string]bool{"sent": true}, s.sendPlan(ctx, a, vin, p))
		case parts[1] == "plan" && r.Method == "DELETE":
			respond(w, map[string]bool{"removed": true}, s.cancelPlan(ctx, a, vin))
		default:
			http.NotFound(w, r)
		}
	default:
		http.NotFound(w, r)
	}
}

func (s *Server) createAccount(w http.ResponseWriter, r *http.Request) {
	client := r.Header.Get("X-Forwarded-For")
	if i := strings.IndexByte(client, ','); i >= 0 {
		client = client[:i]
	}
	if client == "" {
		client = r.RemoteAddr
	}
	s.mu.Lock()
	recent := s.created[client][:0]
	for _, t := range s.created[client] {
		if time.Since(t) < time.Hour {
			recent = append(recent, t)
		}
	}
	if len(recent) >= 5 || s.store.Count() >= s.maxUsers {
		s.mu.Unlock()
		jsonError(w, http.StatusTooManyRequests, "too many new connections, try again later")
		return
	}
	s.created[client] = append(recent, time.Now())
	s.mu.Unlock()
	a, token, err := s.store.Create()
	if err != nil {
		log.Print(err)
		jsonError(w, http.StatusInternalServerError, "couldn't create the key")
		return
	}
	st := s.status(a)
	st.Token = a.ID + "." + token
	w.WriteHeader(http.StatusCreated)
	writeJSON(w, st)
}

func (s *Server) setApp(ctx context.Context, w http.ResponseWriter, r *http.Request, a *Account) {
	var in struct {
		ClientID     string `json:"client_id"`
		ClientSecret string `json:"client_secret"`
	}
	if err := decode(r, &in); err != nil {
		jsonError(w, http.StatusBadRequest, err.Error())
		return
	}
	in.ClientID, in.ClientSecret = strings.TrimSpace(in.ClientID), strings.TrimSpace(in.ClientSecret)
	if len(in.ClientID) < 8 || len(in.ClientID) > 100 || len(in.ClientSecret) < 8 || len(in.ClientSecret) > 200 {
		jsonError(w, http.StatusBadRequest, "paste the client ID and client secret from the developer app")
		return
	}
	if err := registerPartner(ctx, in.ClientID, in.ClientSecret, s.domain(a)); err != nil {
		jsonError(w, http.StatusBadGateway, "Tesla didn't accept the app: "+err.Error())
		return
	}
	a.ClientID = in.ClientID
	a.ClientSecret = s.store.seal([]byte(in.ClientSecret))
	a.Registered = true
	a.Refresh, a.Access = nil, nil // tokens belong to the previous app
	if err := s.store.Save(a); err != nil {
		jsonError(w, http.StatusInternalServerError, "couldn't save")
		return
	}
	writeJSON(w, s.status(a))
}

func (s *Server) login(w http.ResponseWriter, a *Account) {
	if a.ClientID == "" {
		jsonError(w, http.StatusConflict, "add the developer app first")
		return
	}
	a.State = randomToken()
	a.StateExp = time.Now().Add(15 * time.Minute)
	if err := s.store.Save(a); err != nil {
		jsonError(w, http.StatusInternalServerError, "couldn't save")
		return
	}
	u := authorizeURL + "?" + url.Values{
		"response_type":         {"code"},
		"client_id":             {a.ClientID},
		"redirect_uri":          {s.redirectURI(a)},
		"scope":                 {userScopes},
		"state":                 {a.State},
		"locale":                {"da-DK"},
		"prompt_missing_scopes": {"true"},
	}.Encode()
	writeJSON(w, map[string]string{"url": u})
}

// MARK: - Helpers

func decode(r *http.Request, v any) error {
	d := json.NewDecoder(http.MaxBytesReader(nil, r.Body, 1<<14))
	d.DisallowUnknownFields()
	if err := d.Decode(v); err != nil {
		return errors.New("invalid JSON body")
	}
	return nil
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	json.NewEncoder(w).Encode(v)
}

func jsonError(w http.ResponseWriter, code int, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(map[string]string{"error": msg})
}

func respond(w http.ResponseWriter, v any, err error) {
	var te *TeslaError
	switch {
	case err == nil:
		writeJSON(w, v)
	case errors.Is(err, errNotSignedIn):
		jsonError(w, http.StatusUnauthorized, "sign in with Tesla again")
	case errors.As(err, &te):
		jsonError(w, http.StatusBadGateway, te.Error())
	case errors.Is(err, context.DeadlineExceeded):
		jsonError(w, http.StatusGatewayTimeout, "the car didn't answer in time")
	default:
		log.Print(err)
		jsonError(w, http.StatusBadGateway, err.Error())
	}
}
