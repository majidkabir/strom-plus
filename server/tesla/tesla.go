package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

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

type tokenResponse struct {
	AccessToken  string `json:"access_token"`
	RefreshToken string `json:"refresh_token"`
	ExpiresIn    int    `json:"expires_in"`
}

func postToken(ctx context.Context, form url.Values) (*tokenResponse, error) {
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
	var t tokenResponse
	if err := json.Unmarshal(body, &t); err != nil {
		return nil, err
	}
	if t.AccessToken == "" {
		return nil, errors.New("Tesla returned no access token")
	}
	return &t, nil
}

// registerPartner registers the account's domain (and so its public key) with Tesla,
// using the user's own developer app. Tesla then fetches the key from the domain.
func registerPartner(ctx context.Context, clientID, clientSecret, domain string) error {
	t, err := postToken(ctx, url.Values{
		"grant_type":    {"client_credentials"},
		"client_id":     {clientID},
		"client_secret": {clientSecret},
		"scope":         {"openid vehicle_device_data vehicle_charging_cmds"},
		"audience":      {fleetAPI},
	})
	if err != nil {
		return err
	}
	body, _ := json.Marshal(map[string]string{"domain": domain})
	req, err := http.NewRequestWithContext(ctx, "POST", fleetAPI+"/api/1/partner_accounts", strings.NewReader(string(body)))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+t.AccessToken)
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return err
	}
	_, err = readTesla(resp)
	return err
}

// accessToken returns a valid user access token, refreshing it when needed.
func (s *Server) accessToken(ctx context.Context, a *Account) (string, error) {
	if len(a.Refresh) == 0 {
		return "", errNotSignedIn
	}
	if time.Until(a.AccessExp) > 5*time.Minute {
		b, err := s.store.open(a.Access)
		if err == nil && len(b) > 0 {
			return string(b), nil
		}
	}
	refresh, err := s.store.open(a.Refresh)
	if err != nil {
		return "", err
	}
	t, err := postToken(ctx, url.Values{
		"grant_type":    {"refresh_token"},
		"client_id":     {a.ClientID},
		"refresh_token": {string(refresh)},
	})
	if err != nil {
		var te *TeslaError
		if errors.As(err, &te) && (te.Status == 400 || te.Status == 401) {
			// The refresh token is no longer valid: the user must sign in again.
			a.Refresh, a.Access = nil, nil
			_ = s.store.Save(a)
			return "", errNotSignedIn
		}
		return "", err
	}
	s.keepTokens(a, t)
	if err := s.store.Save(a); err != nil {
		return "", err
	}
	return t.AccessToken, nil
}

func (s *Server) keepTokens(a *Account, t *tokenResponse) {
	a.Access = s.store.seal([]byte(t.AccessToken))
	if t.RefreshToken != "" {
		a.Refresh = s.store.seal([]byte(t.RefreshToken))
	}
	a.AccessExp = time.Now().Add(time.Duration(t.ExpiresIn) * time.Second)
}

var errNotSignedIn = errors.New("not signed in to Tesla")

// fleet calls the Fleet API with the user's token. GET when body is nil.
func (s *Server) fleet(ctx context.Context, a *Account, method, path string, body any) ([]byte, error) {
	token, err := s.accessToken(ctx, a)
	if err != nil {
		return nil, err
	}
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

func (s *Server) vehicles(ctx context.Context, a *Account) ([]Vehicle, error) {
	b, err := s.fleet(ctx, a, "GET", "/api/1/vehicles", nil)
	if err != nil {
		return nil, err
	}
	var r struct {
		Response []struct {
			VIN         string `json:"vin"`
			DisplayName string `json:"display_name"`
			State       string `json:"state"`
		} `json:"response"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return nil, err
	}
	out := []Vehicle{}
	for _, v := range r.Response {
		out = append(out, Vehicle{VIN: v.VIN, Name: v.DisplayName, State: v.State})
	}
	return out, nil
}

// keyPaired asks Tesla whether this account's key is on the car.
func (s *Server) keyPaired(ctx context.Context, a *Account, vin string) (bool, error) {
	b, err := s.fleet(ctx, a, "POST", "/api/1/vehicles/fleet_status", map[string][]string{"vins": {vin}})
	if err != nil {
		return false, err
	}
	var r struct {
		Response struct {
			KeyPairedVINs []string `json:"key_paired_vins"`
		} `json:"response"`
	}
	if err := json.Unmarshal(b, &r); err != nil {
		return false, err
	}
	for _, v := range r.Response.KeyPairedVINs {
		if v == vin {
			return true, nil
		}
	}
	return false, nil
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

// chargeState reads the battery without waking the car (waking costs money and battery).
func (s *Server) chargeState(ctx context.Context, a *Account, vin string) (*ChargeState, error) {
	b, err := s.fleet(ctx, a, "GET", "/api/1/vehicles/"+url.PathEscape(vin)+"/vehicle_data?endpoints=charge_state", nil)
	var te *TeslaError
	if errors.As(err, &te) && te.Status == 408 {
		return &ChargeState{Asleep: true}, nil
	}
	if err != nil {
		return nil, err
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
		return nil, err
	}
	c := r.Response.ChargeState
	return &ChargeState{BatteryLevel: c.BatteryLevel, ChargeLimit: c.ChargeLimitSoc, ChargingState: c.ChargingState,
		ChargerPowerKW: c.ChargerPower, MinutesToFull: c.MinutesToFullCharge, Updated: c.Timestamp / 1000}, nil
}

// wake wakes the car and waits until it is online (up to a minute).
func (s *Server) wake(ctx context.Context, a *Account, vin string) error {
	for i := 0; i < 12; i++ {
		b, err := s.fleet(ctx, a, "POST", "/api/1/vehicles/"+url.PathEscape(vin)+"/wake_up", nil)
		if err != nil {
			return err
		}
		var r struct {
			Response struct {
				State string `json:"state"`
			} `json:"response"`
		}
		if json.Unmarshal(b, &r) == nil && r.Response.State == "online" {
			return nil
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(5 * time.Second):
		}
	}
	return errors.New("the car didn't wake up within a minute")
}

func (s *Server) location(ctx context.Context, a *Account, vin string) (lat, lon float64, err error) {
	b, err := s.fleet(ctx, a, "GET", "/api/1/vehicles/"+url.PathEscape(vin)+"/vehicle_data?endpoints=location_data", nil)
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

// Plan is one charge: start and end in Danish time, and the charge limit.
type Plan struct {
	Start time.Time `json:"start"`
	End   time.Time `json:"end"`
	Limit int       `json:"limit"`
}

var copenhagen = mustZone("Europe/Copenhagen")

func mustZone(name string) *time.Location {
	z, err := time.LoadLocation(name)
	if err != nil {
		panic(err)
	}
	return z
}

// schedule turns a plan into a one-time charge schedule at the car's current place.
func schedule(p Plan, lat, lon float64) *vehicle.ChargeSchedule {
	start, end := p.Start.In(copenhagen), p.End.In(copenhagen)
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

func (p Plan) check(now time.Time) error {
	switch {
	case p.Limit < 50 || p.Limit > 100:
		return errors.New("limit must be 50–100 %")
	case !p.End.After(p.Start):
		return errors.New("end must be after start")
	case p.End.Sub(p.Start) > 24*time.Hour:
		return errors.New("a charge can last at most 24 hours")
	case p.Start.Before(now.Add(-15 * time.Minute)), p.Start.After(now.Add(48 * time.Hour)):
		return errors.New("start must be within the next 48 hours")
	}
	return nil
}

// sendPlan wakes the car and sends the signed commands: charge limit, then the schedule.
func (s *Server) sendPlan(ctx context.Context, a *Account, vin string, p Plan) error {
	if err := s.wake(ctx, a, vin); err != nil {
		return err
	}
	lat, lon, err := s.location(ctx, a, vin)
	if err != nil {
		return err
	}
	car, err := s.connect(ctx, a, vin)
	if err != nil {
		return err
	}
	defer car.Disconnect()
	if err := car.ChangeChargeLimit(ctx, int32(p.Limit)); err != nil {
		return fmt.Errorf("charge limit: %w", err)
	}
	if err := car.AddChargeSchedule(ctx, schedule(p, lat, lon)); err != nil {
		return fmt.Errorf("charge schedule: %w", err)
	}
	return nil
}

// cancelPlan removes Strøm+'s schedule from the car.
func (s *Server) cancelPlan(ctx context.Context, a *Account, vin string) error {
	if err := s.wake(ctx, a, vin); err != nil {
		return err
	}
	car, err := s.connect(ctx, a, vin)
	if err != nil {
		return err
	}
	defer car.Disconnect()
	return car.RemoveChargeSchedule(ctx, scheduleID)
}

func (s *Server) connect(ctx context.Context, a *Account, vin string) (*vehicle.Vehicle, error) {
	token, err := s.accessToken(ctx, a)
	if err != nil {
		return nil, err
	}
	scalar, err := s.store.open(a.PrivateKey)
	if err != nil {
		return nil, err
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
		return nil, fmt.Errorf("the car didn't accept Strøm+'s key (add the key in the Tesla app first): %w", err)
	}
	return car, nil
}
