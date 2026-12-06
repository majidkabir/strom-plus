package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/x509"
	"encoding/base32"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

// Account is one Strøm+ user's Tesla link: their own key pair, their own Tesla
// developer app and their own tokens. Secrets are encrypted at rest.
type Account struct {
	ID         string    `json:"id"`
	TokenHash  string    `json:"token_hash"` // sha256 of the app's bearer token
	Created    time.Time `json:"created"`
	PrivateKey []byte    `json:"private_key"` // encrypted P-256 scalar
	PublicPEM  string    `json:"public_pem"`

	ClientID     string `json:"client_id,omitempty"`
	ClientSecret []byte `json:"client_secret,omitempty"` // encrypted
	Registered   bool   `json:"registered,omitempty"`    // partner account registered for the domain

	Refresh   []byte    `json:"refresh,omitempty"` // encrypted
	Access    []byte    `json:"access,omitempty"`  // encrypted
	AccessExp time.Time `json:"access_exp,omitempty"`

	State    string    `json:"state,omitempty"` // OAuth state while signing in
	StateExp time.Time `json:"state_exp,omitempty"`
}

var idPattern = regexp.MustCompile(`^[a-z2-7]{10}$`)

// Store keeps accounts as one JSON file each, written atomically.
type Store struct {
	dir  string
	aead cipher.AEAD
	mu   sync.Mutex
}

func OpenStore(dir string) (*Store, error) {
	if err := os.MkdirAll(filepath.Join(dir, "accounts"), 0o700); err != nil {
		return nil, err
	}
	keyPath := filepath.Join(dir, "data.key")
	key, err := os.ReadFile(keyPath)
	if errors.Is(err, os.ErrNotExist) {
		key = make([]byte, 32)
		if _, err := rand.Read(key); err != nil {
			return nil, err
		}
		if err := os.WriteFile(keyPath, key, 0o600); err != nil {
			return nil, err
		}
	} else if err != nil {
		return nil, err
	}
	if len(key) != 32 {
		return nil, fmt.Errorf("%s: want 32 bytes", keyPath)
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	return &Store{dir: dir, aead: aead}, nil
}

func (s *Store) seal(plain []byte) []byte {
	if plain == nil {
		return nil
	}
	nonce := make([]byte, s.aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		panic(err)
	}
	return s.aead.Seal(nonce, nonce, plain, nil)
}

func (s *Store) open(sealed []byte) ([]byte, error) {
	if len(sealed) == 0 {
		return nil, nil
	}
	n := s.aead.NonceSize()
	if len(sealed) < n {
		return nil, errors.New("sealed value too short")
	}
	return s.aead.Open(nil, sealed[:n], sealed[n:], nil)
}

func (s *Store) path(id string) string { return filepath.Join(s.dir, "accounts", id+".json") }

func randomID() string {
	b := make([]byte, 7)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return strings.ToLower(base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(b))[:10]
}

func randomToken() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b)
}

func hashToken(t string) string {
	h := sha256.Sum256([]byte(t))
	return hex.EncodeToString(h[:])
}

// Create makes an account with a fresh P-256 key pair and returns it with its bearer token.
func (s *Store) Create() (*Account, string, error) {
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, "", err
	}
	der, err := x509.MarshalPKIXPublicKey(&priv.PublicKey)
	if err != nil {
		return nil, "", err
	}
	scalar := make([]byte, 32)
	priv.D.FillBytes(scalar)
	token := randomToken()
	a := &Account{
		ID:         randomID(),
		TokenHash:  hashToken(token),
		Created:    time.Now().UTC(),
		PrivateKey: s.seal(scalar),
		PublicPEM:  string(pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: der})),
	}
	if err := s.Save(a); err != nil {
		return nil, "", err
	}
	return a, token, nil
}

func (s *Store) Get(id string) (*Account, error) {
	if !idPattern.MatchString(id) {
		return nil, os.ErrNotExist
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	b, err := os.ReadFile(s.path(id))
	if err != nil {
		return nil, err
	}
	var a Account
	if err := json.Unmarshal(b, &a); err != nil {
		return nil, err
	}
	return &a, nil
}

// Authenticate finds the account for "id.token" bearer credentials.
func (s *Store) Authenticate(bearer string) (*Account, error) {
	id, token, ok := strings.Cut(bearer, ".")
	if !ok {
		return nil, os.ErrNotExist
	}
	a, err := s.Get(id)
	if err != nil {
		return nil, err
	}
	if subtle.ConstantTimeCompare([]byte(a.TokenHash), []byte(hashToken(token))) != 1 {
		return nil, os.ErrNotExist
	}
	return a, nil
}

func (s *Store) Save(a *Account) error {
	b, err := json.MarshalIndent(a, "", " ")
	if err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	tmp := s.path(a.ID) + ".tmp"
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	if _, err := f.Write(b); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, s.path(a.ID))
}

func (s *Store) Delete(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	err := os.Remove(s.path(id))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// Count is used to cap how many accounts can be made.
func (s *Store) Count() int {
	entries, _ := os.ReadDir(filepath.Join(s.dir, "accounts"))
	return len(entries)
}
