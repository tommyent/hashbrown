# Issue supporter keys

Hashbrown is free, including editing. Key purchases and the **Supported by** toolbar spot are off in this build. When enabled, a one-time key hides the spot on up to three of the buyer’s Macs.

Keys use Ed25519 signatures. The app verifies keys with `LicenseKey.publicKey`. The seller’s private signing key lives in the Keychain as `Hashbrown license signing key`. Keep a backup in a password manager. Losing the private key stops new key issuance. Changing the signing key and its corresponding public key invalidates keys already sold.

```sh
scripts/license.sh issue "Buyer name or email" ORDER-123
```

Anyone with the key can read the buyer name or email and order ID it contains. The command prints the key and a `hashbrown://activate?key=…` link for the receipt. Buyers can also paste the key in **Settings → Supporter**.
