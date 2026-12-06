# strom-tesla

Small server that lets Strøm+ read a Tesla's battery and send it a charging time.

Each user brings their **own Tesla developer app** (Tesla bills API use to the app's owner, and every
account has a monthly free allowance that covers one person's car). The server gives each user:

- a key pair, with the public key at `https://<id>.tesla.sootcase.org/.well-known/appspecific/com.tesla.3p.public-key.pem`
- the OAuth redirect `https://<id>.tesla.sootcase.org/callback`
- signed vehicle commands (Tesla's [vehicle-command](https://github.com/teslamotors/vehicle-command) library):
  charge limit and a one-time charge schedule at the car's current place

Secrets (private keys, client secrets, tokens) are encrypted at rest with a key in the data folder.

| Env | Default |
|---|---|
| `TESLA_BASE_DOMAIN` | `tesla.sootcase.org` |
| `TESLA_DATA_DIR` | `/data` |
| `TESLA_ADDR` | `:8095` |

`GET /ask?domain=` answers 200 for the base domain and known account hosts (for Caddy's on-demand TLS).

## API (base host, `Authorization: Bearer <token>` except the first)

| | |
|---|---|
| `POST /v1/accounts` | new key pair; returns the domain, redirect URI, pairing link and the token (once) |
| `GET /v1/account` · `DELETE /v1/account` | status · delete everything |
| `PUT /v1/account/app` | `{client_id, client_secret}`: registers the domain with Tesla |
| `POST /v1/account/login` | Tesla sign-in URL; the callback returns to `stromplus://tesla/connected` |
| `GET /v1/vehicles` | the account's cars |
| `GET /v1/vehicles/{vin}/charge` | battery and limit, without waking the car |
| `GET /v1/vehicles/{vin}/key` | whether the key is on the car |
| `PUT /v1/vehicles/{vin}/plan` | `{start, end, limit}`: wakes the car, sets the limit and a one-time schedule |
| `DELETE /v1/vehicles/{vin}/plan` | removes Strøm+'s schedule |
