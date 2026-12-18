// Package stromtesla is built into the Strøm+ app with gomobile. It talks to Tesla's Fleet API
// from the phone: the car key is made and kept on the phone, and charge commands are signed here
// with Tesla's own vehicle-command library. There is no server in between.
//
// Every exported function returns one JSON string, {"ok":true,"data":…} or {"ok":false,"error":"…"},
// so the Swift side has a single, simple shape to read.
package stromtesla

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
	_ "time/tzdata" // Danish time on any phone setting

	"github.com/teslamotors/vehicle-command/pkg/account"
	"github.com/teslamotors/vehicle-command/pkg/protocol"
	"github.com/teslamotors/vehicle-command/pkg/vehicle"
)

// Tesla endpoints. Strøm+ is for Denmark, so everything uses the EU region.
var (
	authorizeURL = "https://auth.tesla.com/oauth2/v3/authorize"
	tokenURL     = "https://fleet-auth.prd.vn.cloud.tesla.com/oauth2/v3/token"
	fleetAPI     = "https://fleet-api.prd.eu.vn.cloud.tesla.com"
	userScopes   = "openid offline_access vehicle_device_data vehicle_location vehicle_charging_cmds"
	userAgent    = "StromPlus/1.0"
)

// scheduleID is the id of the one charge schedule Strøm+ keeps in a car, so a new plan replaces the last one.
const scheduleID = 1765000000

var httpClient = &http.Client{Timeout: 30 * time.Second}

func result(data any, err error) string {
	var b []byte
	if err != nil {
		b, _ = json.Marshal(map[string]any{"ok": false, "error": err.Error()})
	} else {
		b, _ = json.Marshal(map[string]any{"ok": true, "data": data})
	}
	return string(b)
}

func withTimeout(d time.Duration) (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.Background(), d)
}

// MARK: - Key

// NewKey makes a P-256 key pair: the private scalar (hex, for the Keychain) and the public key
// (PEM, for https://<domain>/.well-known/appspecific/com.tesla.3p.public-key.pem).
func NewKey() string {
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return result(nil, err)
	}
	pub, err := publicPEM(priv)
	if err != nil {
		return result(nil, err)
	}
	scalar := make([]byte, 32)
	priv.D.FillBytes(scalar)
	return result(map[string]string{"private": hex.EncodeToString(scalar), "public": pub}, nil)
}

func publicPEM(priv *ecdsa.PrivateKey) (string, error) {
	der, err := x509.MarshalPKIXPublicKey(&priv.PublicKey)
	if err != nil {
		return "", err
	}
	return string(pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: der})), nil
}

// PublicKey gives the public key (PEM) of a private scalar, to show it again.
func PublicKey(privateHex string) string {
	priv, err := privateKey(privateHex)
	if err != nil {
		return result(nil, err)
	}
	pub, err := publicPEM(priv)
	return result(pub, err)
}

func privateKey(privateHex string) (*ecdsa.PrivateKey, error) {
	scalar, err := hex.DecodeString(strings.TrimSpace(privateHex))
	if err != nil || len(scalar) != 32 {
		return nil, errors.New("the car key on this phone is damaged; make a new one")
	}
	k, err := ecdsaFromScalar(scalar)
	if err != nil {
		return nil, err
	}
	return k, nil
}

// KeyOnline checks that the public key is served at the domain, as Tesla will fetch it.
func KeyOnline(domain, privateHex string) string {
	priv, err := privateKey(privateHex)
	if err != nil {
		return result(nil, err)
	}
	want, _ := publicPEM(priv)
	ctx, cancel := withTimeout(20 * time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://"+domain+"/.well-known/appspecific/com.tesla.3p.public-key.pem", nil)
	resp, err := httpClient.Do(req)
	if err != nil {
		return result(nil, err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<14))
	if resp.StatusCode != 200 {
		return result(nil, fmt.Errorf("%s answered %d for the key", domain, resp.StatusCode))
	}
	if strings.TrimSpace(string(body)) != strings.TrimSpace(want) {
		return result(nil, fmt.Errorf("%s shows another key than this phone's", domain))
	}
	return result(true, nil)
}

// MARK: - Tesla account

// TeslaError carries Tesla's own message, so the app can show what went wrong.
type TeslaError struct {
	Status  int
	Message string
}

func (e *TeslaError) Error() string { return fmt.Sprintf("Tesla answered %d: %s", e.Status, e.Message) }

func readTesla(resp *http.Response) ([]byte, error) {
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode/100 != 2 {
		msg := strings.TrimSpace(string(body))
		var e struct {
			Error            string `json:"error"`
			ErrorDescription string `json:"error_description"`
		}
		if json.Unmarshal(body, &e) == nil && e.Error != "" {
			msg = e.Error
			if e.ErrorDescription != "" {
				msg += ": " + e.ErrorDescription
			}
		}
		if len(msg) > 300 {
			msg = msg[:300]
		}
		return nil, &TeslaError{Status: resp.StatusCode, Message: msg}
	}
	return body, nil
}

type tokens struct {
	Access    string `json:"access"`
	Refresh   string `json:"refresh"`
	ExpiresAt int64  `json:"expires_at"` // unix seconds
}

func postToken(form url.Values) (*tokens, error) {
	ctx, cancel := withTimeout(30 * time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "POST", tokenURL, strings.NewReader(form.Encode()))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	body, err := readTesla(resp)
	if err != nil {
		return nil, err
	}
	var t struct {
		AccessToken  string `json:"access_token"`
		RefreshToken string `json:"refresh_token"`
		ExpiresIn    int64  `json:"expires_in"`
	}
	if err := json.Unmarshal(body, &t); err != nil {
		return nil, err
	}
	if t.AccessToken == "" {
		return nil, errors.New("Tesla returned no access token")
	}
	return &tokens{Access: t.AccessToken, Refresh: t.RefreshToken, ExpiresAt: time.Now().Unix() + t.ExpiresIn}, nil
}

// RegisterPartner registers the domain (and so its public key) with Tesla through the user's
// own developer app. Tesla fetches the key from the domain while doing it.
func RegisterPartner(clientID, clientSecret, domain string) string {
	t, err := postToken(url.Values{
		"grant_type":    {"client_credentials"},
		"client_id":     {clientID},
		"client_secret": {clientSecret},
		"scope":         {"openid vehicle_device_data vehicle_charging_cmds"},
		"audience":      {fleetAPI},
	})
	if err != nil {
		return result(nil, err)
	}
	ctx, cancel := withTimeout(30 * time.Second)
	defer cancel()
	body, _ := json.Marshal(map[string]string{"domain": domain})
	req, _ := http.NewRequestWithContext(ctx, "POST", fleetAPI+"/api/1/partner_accounts", strings.NewReader(string(body)))
	req.Header.Set("Authorization", "Bearer "+t.Access)
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return result(nil, err)
	}
	_, err = readTesla(resp)
	return result(err == nil, err)
}

// SignInURL is the Tesla sign-in page for the user's developer app.
func SignInURL(clientID, redirectURI, state string) string {
	return authorizeURL + "?" + url.Values{
		"response_type":         {"code"},
		"client_id":             {clientID},
		"redirect_uri":          {redirectURI},
		"scope":                 {userScopes},
		"state":                 {state},
		"locale":                {"da-DK"},
		"prompt_missing_scopes": {"true"},
	}.Encode()
}

// ExchangeCode turns the sign-in's code into tokens.
func ExchangeCode(clientID, clientSecret, code, redirectURI string) string {
	t, err := postToken(url.Values{
		"grant_type":    {"authorization_code"},
		"client_id":     {clientID},
		"client_secret": {clientSecret},
		"code":          {code},
		"audience":      {fleetAPI},
		"redirect_uri":  {redirectURI},
	})
	return result(t, err)
}

// RefreshTokens gets a new access token (Tesla also returns a new refresh token).
func RefreshTokens(clientID, refreshToken string) string {
	t, err := postToken(url.Values{
		"grant_type":    {"refresh_token"},
		"client_id":     {clientID},
		"refresh_token": {refreshToken},
	})
	return result(t, err)
}

// MARK: - Cars

func fleet(ctx context.Context, token, method, path string, body any) ([]byte, error) {
	var r io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		r = strings.NewReader(string(b))
	}
	req, err := http.NewRequestWithContext(ctx, method, fleetAPI+path, r)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", userAgent)
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	return readTesla(resp)
}

type Vehicle struct {
	VIN   string `json:"vin"`
	Name  string `json:"name"`
	State string `json:"state"` // online, asleep, offline
}

// Vehicles lists the account's cars.
func Vehicles(token string) string {
	ctx, cancel := withTimeout(30 * time.Second)
	defer cancel()
	b, err := fleet(ctx, token, "GET", "/api/1/vehicles", nil)
	if err != nil {
		return result(nil, err)
	}
	var r struct {
		Response []struct {
			VIN         string `json:"vin"`
			DisplayName string `json:"display_name"`
			State       string `json:"state"`
		} `json:"response"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return result(nil, err)
	}
	out := []Vehicle{}
	for _, v := range r.Response {
		out = append(out, Vehicle{VIN: v.VIN, Name: v.DisplayName, State: v.State})
	}
	return result(out, nil)
}

// KeyPaired tells whether the phone's key is on the car.
func KeyPaired(token, vin string) string {
	ctx, cancel := withTimeout(30 * time.Second)
	defer cancel()
	b, err := fleet(ctx, token, "POST", "/api/1/vehicles/fleet_status", map[string][]string{"vins": {vin}})
	if err != nil {
		return result(nil, err)
	}
	var r struct {
		Response struct {
			KeyPairedVINs []string `json:"key_paired_vins"`
		} `json:"response"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return result(nil, err)
	}
	for _, v := range r.Response.KeyPairedVINs {
		if v == vin {
			return result(true, nil)
		}
	}
	return result(false, nil)
}

type ChargeState struct {
	Asleep         bool    `json:"asleep"`
	BatteryLevel   int     `json:"battery_level"`
	ChargeLimit    int     `json:"charge_limit"`
	ChargingState  string  `json:"charging_state"`
	ChargerPowerKW float64 `json:"charger_power_kw"`
	MinutesToFull  int     `json:"minutes_to_full"`
	Updated        int64   `json:"updated"` // unix seconds
}

// Charge reads the battery without waking the car (waking costs money and battery).
func Charge(token, vin string) string {
	ctx, cancel := withTimeout(30 * time.Second)
	defer cancel()
	b, err := fleet(ctx, token, "GET", "/api/1/vehicles/"+url.PathEscape(vin)+"/vehicle_data?endpoints=charge_state", nil)
	var te *TeslaError
	if errors.As(err, &te) && te.Status == 408 {
		return result(ChargeState{Asleep: true}, nil)
	}
	if err != nil {
		return result(nil, err)
	}
	var r struct {
		Response struct {
			ChargeState struct {
				BatteryLevel        int     `json:"battery_level"`
				ChargeLimitSoc      int     `json:"charge_limit_soc"`
				ChargingState       string  `json:"charging_state"`
				ChargerPower        float64 `json:"charger_power"`
				MinutesToFullCharge int     `json:"minutes_to_full_charge"`
				Timestamp           int64   `json:"timestamp"`
			} `json:"charge_state"`
		} `json:"response"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return result(nil, err)
	}
	c := r.Response.ChargeState
	return result(ChargeState{BatteryLevel: c.BatteryLevel, ChargeLimit: c.ChargeLimitSoc, ChargingState: c.ChargingState,
		ChargerPowerKW: c.ChargerPower, MinutesToFull: c.MinutesToFullCharge, Updated: c.Timestamp / 1000}, nil)
}

// wakePause is how long wake waits between looks at the car.
var wakePause = 5 * time.Second

// wake asks the car to wake up once, then waits for it to come online by reading its state, which
// doesn't wake it. Tesla charges each wake_up as much as 10 data reads and allows only 3 a minute, so
// asking again every few seconds cost money and was refused by a car that took long to wake.
func wake(ctx context.Context, token, vin string) error {
	path := "/api/1/vehicles/" + url.PathEscape(vin)
	b, err := fleet(ctx, token, "POST", path+"/wake_up", nil)
	if err != nil {
		return err
	}
	for i := 0; ; i++ {
		var r struct {
			Response struct {
				State string `json:"state"`
			} `json:"response"`
		}
		if json.Unmarshal(b, &r) == nil && r.Response.State == "online" {
			return nil
		}
		if i == 12 {
			return errors.New("the car didn't wake up within a minute")
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(wakePause):
		}
		if b, err = fleet(ctx, token, "GET", path, nil); err != nil {
			return err
		}
	}
}

func location(ctx context.Context, token, vin string) (lat, lon float64, err error) {
	b, err := fleet(ctx, token, "GET", "/api/1/vehicles/"+url.PathEscape(vin)+"/vehicle_data?endpoints=location_data", nil)
	if err != nil {
		return 0, 0, err
	}
	var r struct {
		Response struct {
			DriveState struct {
				Latitude  float64 `json:"latitude"`
				Longitude float64 `json:"longitude"`
			} `json:"drive_state"`
		} `json:"response"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return 0, 0, err
	}
	if r.Response.DriveState.Latitude == 0 && r.Response.DriveState.Longitude == 0 {
		return 0, 0, errors.New("the car didn't share its location (allow Vehicle Location for the app)")
	}
	return r.Response.DriveState.Latitude, r.Response.DriveState.Longitude, nil
}

var copenhagen = func() *time.Location {
	z, err := time.LoadLocation("Europe/Copenhagen")
	if err != nil {
		panic(err)
	}
	return z
}()

// schedule turns a charge into a one-time charge schedule at the car's current place.
func schedule(start, end time.Time, lat, lon float64) *vehicle.ChargeSchedule {
	start, end = start.In(copenhagen), end.In(copenhagen)
	return &vehicle.ChargeSchedule{
		Id:           scheduleID,
		Name:         "Strøm+",
		DaysOfWeek:   1 << int(start.Weekday()), // Sunday = 1, as in Tesla's day mask
		StartEnabled: true,
		StartTime:    int32(start.Hour()*60 + start.Minute()),
		EndEnabled:   true,
		EndTime:      int32(end.Hour()*60 + end.Minute()),
		OneTime:      true,
		Enabled:      true,
		Latitude:     float32(lat),
		Longitude:    float32(lon),
	}
}

func checkPlan(start, end time.Time, limit int, now time.Time) error {
	switch {
	case limit < 50 || limit > 100:
		return errors.New("limit must be 50–100 %")
	case !end.After(start):
		return errors.New("end must be after start")
	case end.Sub(start) > 24*time.Hour:
		return errors.New("a charge can last at most 24 hours")
	case start.Before(now.Add(-15 * time.Minute)), start.After(now.Add(48 * time.Hour)):
		return errors.New("start must be within the next 48 hours")
	}
	return nil
}

func connect(ctx context.Context, token, vin, privateHex string) (*vehicle.Vehicle, error) {
	scalar, err := hex.DecodeString(strings.TrimSpace(privateHex))
	if err != nil || len(scalar) != 32 {
		return nil, errors.New("the car key on this phone is damaged; make a new one")
	}
	acct, err := account.New(token, userAgent)
	if err != nil {
		return nil, err
	}
	car, err := acct.GetVehicle(ctx, vin, protocol.UnmarshalECDHPrivateKey(scalar), nil)
	if err != nil {
		return nil, err
	}
	if err := car.Connect(ctx); err != nil {
		return nil, err
	}
	if err := car.StartSession(ctx, nil); err != nil {
		car.Disconnect()
		return nil, fmt.Errorf("the car didn't accept the key (add it in the Tesla app first): %w", err)
	}
	return car, nil
}

// SendPlan wakes the car and sends the signed commands: charge limit, then a one-time schedule
// from start to end (unix seconds) at the car's current place.
func SendPlan(token, vin, privateHex string, startUnix, endUnix int64, limit int) string {
	start, end := time.Unix(startUnix, 0), time.Unix(endUnix, 0)
	if err := checkPlan(start, end, limit, time.Now()); err != nil {
		return result(nil, err)
	}
	ctx, cancel := withTimeout(150 * time.Second)
	defer cancel()
	if err := wake(ctx, token, vin); err != nil {
		return result(nil, err)
	}
	lat, lon, err := location(ctx, token, vin)
	if err != nil {
		return result(nil, err)
	}
	car, err := connect(ctx, token, vin, privateHex)
	if err != nil {
		return result(nil, err)
	}
	defer car.Disconnect()
	// A limit that is already the one asked for comes back as "already_set": that's fine, go on to the schedule.
	if err := car.ChangeChargeLimit(ctx, int32(limit)); err != nil && !alreadySet(err) {
		return result(nil, fmt.Errorf("charge limit: %w", err))
	}
	if err := car.AddChargeSchedule(ctx, schedule(start, end, lat, lon)); err != nil {
		return result(nil, fmt.Errorf("charge schedule: %w", err))
	}
	return result(true, nil)
}

// alreadySet is the car's answer when a setting already has the value sent.
func alreadySet(err error) bool {
	return err != nil && strings.Contains(err.Error(), "already_set")
}

// CancelPlan removes Strøm+'s schedule from the car.
func CancelPlan(token, vin, privateHex string) string {
	ctx, cancel := withTimeout(150 * time.Second)
	defer cancel()
	if err := wake(ctx, token, vin); err != nil {
		return result(nil, err)
	}
	car, err := connect(ctx, token, vin, privateHex)
	if err != nil {
		return result(nil, err)
	}
	defer car.Disconnect()
	return result(true, car.RemoveChargeSchedule(ctx, scheduleID))
}
