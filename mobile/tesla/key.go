package stromtesla

import (
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/elliptic"
	"math/big"
)

func ecdsaFromScalar(d []byte) (*ecdsa.PrivateKey, error) {
	// Checks the scalar is a valid P-256 private key.
	if _, err := ecdh.P256().NewPrivateKey(d); err != nil {
		return nil, err
	}
	c := elliptic.P256()
	k := &ecdsa.PrivateKey{D: new(big.Int).SetBytes(d)}
	k.Curve = c
	k.X, k.Y = c.ScalarBaseMult(d) //nolint:staticcheck // plain P-256 point for the PEM
	return k, nil
}
