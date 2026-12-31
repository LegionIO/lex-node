# lex-node

Node identity and cluster management for [LegionIO](https://github.com/LegionIO/LegionIO). Handles heartbeat broadcasting, dynamic configuration distribution, cluster secret exchange, Vault token management, and RSA public key distribution between nodes.

**Version**: 0.3.9

This is a core LEX installed by default with LegionIO.

## Installation

Installed automatically as a dependency of `legionio`. To disable:

```json
{
  "extensions": {
    "node": {
      "enabled": false
    }
  }
}
```

## Runners

### Beat

Periodic heartbeat broadcast to the cluster.

- `beat(status:)` - Publishes a heartbeat message with the node hostname, PID, timestamp, and status. Interval is controlled by the `beat_interval` setting.

### Crypt

RSA keypair and cluster secret exchange.

- `push_public_key` - Broadcasts this node's RSA public key to all peers
- `update_public_key(name:, public_key:)` - Stores a received public key in cluster settings
- `delete_public_key(name:)` - Removes a stored public key from cluster settings
- `request_public_keys` - Broadcasts a request for all nodes to send their public keys
- `push_cluster_secret(public_key:, queue_name:)` - Encrypts the cluster secret with a peer's RSA public key and delivers it to their queue
- `request_cluster_secret` - Requests the cluster secret from peers
- `receive_cluster_secret(message:)` - Decrypts and stores the cluster secret received from a peer

### Node

Dynamic configuration distribution and node management.

- `message(**hash)` - Merges arbitrary key/value pairs into `Legion::Settings` at runtime
- `update_settings(settings:, restart: false)` - Merges a settings hash into `Legion::Settings`; optionally restarts Legion. Publishes an `UpdateResult` message on completion.
- `update_gem(extension:, version: nil, reload: true)` - Installs or upgrades a LEX gem via `Gem.install`, then reloads Legion. Publishes an `UpdateResult` message on completion.
- `push_public_key` - Broadcasts this node's RSA public key (raw string form)
- `update_public_key(name:, public_key:)` - Stores a received public key in cluster settings
- `push_cluster_secret(public_key:, queue_name:)` - Encrypts and delivers the cluster secret to a peer
- `receive_cluster_secret(message:)` - Decrypts and validates the received secret through Crypt's cluster-secret setter; returns an empty Hash on success
- `receive_vault_token(message:, routing_key:, public_key:)` - Delegates to the Vault runner

### Vault

Vault token lifecycle management.

- `request_token` - Checks if Vault is enabled but not connected, then calls `request_vault_token`
- `request_vault_token` - Broadcasts a request for a Vault token from peers
- `receive_vault_token(message:)` - Decrypts the received Vault token, stores it, and calls `Legion::Crypt.connect_vault`
- `push_vault_token(public_key:, node_name:)` - Encrypts the local Vault token with a peer's RSA public key and delivers it to their queue

## How It Works

Each node periodically calls `beat` to broadcast its presence. On startup, nodes exchange RSA public keys, then use them to securely distribute the cluster shared secret (AES encryption key) and Vault tokens - all encrypted peer-to-peer so no secrets traverse the bus in plaintext.

Receiving a peer secret invalidates the previous derived key and establishes encryption
readiness without writing the secret to Vault. Validation metadata is stored only after
the key is accepted. Malformed secrets raise without replacing the existing key or metadata.

Dynamic config changes (`update_settings`) and gem upgrades (`update_gem`) can be pushed to individual nodes or broadcast to all nodes at runtime. Both operations publish an `UpdateResult` message to `node.<name>.update_result` so the outcome can be observed cluster-wide.

### Cluster Control Settings

Cluster-control broadcasts are configurable under `extensions.node.cluster_control`. By default, auth mode is `auto`: messages are signed and verified when a shared secret is configured, and unsigned messages are allowed when no secret exists for simpler local or homelab deployments.

```json
{
  "extensions": {
    "node": {
      "cluster_control": {
        "auth": {
          "mode": "auto",
          "timestamp_skew_seconds": 300,
          "nonce_bytes": 16
        },
        "queue": {
          "durable": true,
          "exclusive": false,
          "auto_delete": false,
          "queue_type": "classic",
          "expires_ms": 604800000,
          "message_ttl_ms": 86400000,
          "max_length": 1000
        }
      }
    }
  }
}
```

Set `auth.mode` to `required` to force HMAC signatures, or `disabled` to run without cluster-control signatures even when a shared secret is present.

## Transport

- **Exchange**: `node` (topic exchange)
- The receiving connection owns the exclusive, auto-delete `node.<name>` queue. Its receiver binds the node name and `node.crypt.#`, adding `node.data.#` and `node.cache.#` only when those services are connected. The last receiver unbinds its routes before cancellation. Other workers can continue using the private queue. The temporary startup connection still binds cluster control. The separate `crypt`, `vault` and `health` queues retain their existing policies.
- **Messages**: Beat, PublicKey, RequestPublicKeys, PushClusterSecret, RequestClusterSecret, RequestVaultToken, PushVaultToken, UpdateResult

## Requirements

- Ruby >= 3.4
- `legion-crypt >= 1.6.2`
- `legion-transport >= 1.4.33`
- [LegionIO](https://github.com/LegionIO/LegionIO) host with dedicated-channel subscription preparation and extension dispatch policy; verified with released `1.9.52`

## License

MIT

## Development

The suite uses the released `legionio 1.9.52` subscription and actor builders. Run the full repository gates:

```sh
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt
bundle exec rubocop -A
```

CI starts its own RabbitMQ service to check delivery, retries, peer cancellation, replacement and native recovery. The local suite skips that broker example to keep it separate from a running daemon.
