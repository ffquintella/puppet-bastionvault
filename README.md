# bastionvault

Puppet module to install and run the **BastionVault** server (Vault-API
compatible secrets manager) on EL9 / EL10, using **rootless Podman** with
**SELinux enforcing** and **systemd cgroups v2** limits.

Full design lives in [docs/specs.md](docs/specs.md).

## What this module does

- Installs Podman and rootless networking helpers.
- Runs the container on **host networking** by default (`network_mode => 'host'`),
  so it avoids the pasta/passt flow-table socket leak under long-lived HA peer
  connections and reaches host-local services (e.g. ferrogate) over loopback.
  Set `network_mode => 'pasta'` (or `'slirp4netns'`) for the legacy user-mode
  stack with published ports.
- Creates a non-root system user (`bastionvault`) with systemd lingering.
- Renders `config.hcl` (single-node or HA / hiqlite Raft) from parameters.
- Optionally configures HSM auto-unseal (mock or YubiHSM 2) — see
  [HSM auto-unseal](#hsm-auto-unseal).
- Installs a Quadlet `.container` unit under the user's systemd manager.
- Sets SELinux `container_file_t` on the data, config, TLS, and log dirs.
- Drops a cgroups v2 slice override with `MemoryMax`, `CPUQuota`,
  `TasksMax`, and `IOWeight`.
- Brings the service to **running, but uninitialized**.
- Ships two client-only classes: `bastionvault::client` (EL, RPM + wrapper)
  and `bastionvault::windows` (Windows, CLI + GUI via Chocolatey).

## What this module deliberately does NOT do

- **Never** runs `bvault operator init`.
- **Never** handles unseal keys or the root token.
- **Never** generates or rotates TLS material (it places operator-supplied
  files with the right ownership/labels).
- Does not touch firewall rules unless `manage_firewall => true`.

After the service is up, an operator must run `bvault operator init` and
`bvault operator unseal` interactively. See [docs/specs.md §12](docs/specs.md).

## Quick start (single-node)

```puppet
include bastionvault
```

Defaults: `docker.io/bastionvault:0.3.2`, listening on host port `4200`
(bound directly on the host under the default `host` networking mode).

## Custom registry / account / tag

```puppet
class { 'bastionvault':
  registry      => 'registry.example.com',
  image_account => 'platform',         # optional; empty by default
  image_name    => 'bastionvault',
  image_tag     => '0.3.2',
  listen_port   => 4200,
}
```

### Private registry login

```yaml
bastionvault::registry_username: svc-pull
bastionvault::registry_password: ENC[PKCS7,...]   # eyaml, Sensitive
```

Writes `~bastionvault/.config/containers/auth.json` (0600) for `$registry` so the
rootless service can pull. Both parameters must be set together.

## HA cluster (hiqlite Raft)

```puppet
class { 'bastionvault':
  mode             => 'ha',
  node_id          => 1,
  raft_listen_addr => 'bvault-01.example.com',  # this node's FQDN; must NOT be 0.0.0.0
  nodes            => [
    { id => 1, raft_host => 'bvault-01.example.com', raft_port => 8210, api_host => 'bvault-01.example.com', api_port => 8220 },
    { id => 2, raft_host => 'bvault-02.example.com', raft_port => 8210, api_host => 'bvault-02.example.com', api_port => 8220 },
    { id => 3, raft_host => 'bvault-03.example.com', raft_port => 8210, api_host => 'bvault-03.example.com', api_port => 8220 },
  ],
  secret_raft => Sensitive(lookup('bastionvault::secret_raft')),
  secret_api  => Sensitive(lookup('bastionvault::secret_api')),
}
```

`secret_raft` and `secret_api` MUST be identical on every node. Source
them from Hiera eyaml or an external secret store.

> **Bootstrap immutability.** hiqlite persists each node's `addr_raft`/`addr_api`
> (as `<host>:<port>`) into the Raft membership at bootstrap. Changing
> `raft_port`, `internal_api_port`, `raft_listen_addr`, or any per-node
> `raft_host`/`api_host`/`raft_port`/`api_port` after the cluster has been
> bootstrapped produces a malformed bind address on restart (e.g.
> `0.0.0.0:8210:8220`) and the listeners silently fail to come up. If you
> need to change any of these values, wipe `data_dir` on every node and
> rebootstrap. The module enforces uniform ports across `$nodes` and
> refuses `0.0.0.0` as a routable host to make this class of drift loud
> at compile time.

## HSM auto-unseal

Wraps the barrier KEK under an HSM so the server auto-unseals on start with no
operator shares (BastionVault v0.24.0+). Leave `hsm_backend` unset to stay on
Shamir unseal (the default). The **official image ships both HSM backends baked
in** — one image serves production and homologation, and the active backend is
chosen entirely by `hsm_backend`. No special image build is required.

### Mock backend (dev / homolog)

Software-only, **no hardware protection**; the server refuses to start with the
mock when `BVAULT_ENV=production` (or `environment = "production"`), so a
production node must use `yubihsm2` (or Shamir).

```puppet
class { 'bastionvault':
  hsm_backend => 'mock',
  # hsm_node_id defaults to the hostname; single node needs nothing else.
}
```

On first boot the mock self-provisions its key store at
`/var/lib/bvault/data/mock-hsm.json` (inside the data volume, so it survives
restarts). Then run `bvault operator init` once — it returns **no** unseal
shares, and every restart auto-unseals.

### YubiHSM 2 backend (production)

```puppet
class { 'bastionvault':
  hsm_backend   => 'yubihsm2',
  hsm_connector => 'http://127.0.0.1:12345',   # yubihsm-connector on the host
  hsm_password  => Sensitive('...'),            # via Hiera/eyaml in practice
  hsm_auth_key_id => 1,                          # optional; default 1
  hsm_domains     => [1],                        # optional; default [1]
}
```

Under the default `host` networking a connector on the host's loopback is
reachable from the container. The password is written to a 0600 `hsm.env`
EnvironmentFile and referenced from `config.hcl` as
`env:BASTIONVAULT_HSM_PASSWORD` — never rendered into `config.hcl` in the clear.

### Provisioning a YubiHSM 2 with the `bvault` wrapper

`bvault operator hsm provision` is a **local** command: it talks to the
`yubihsm-connector`, not to the server, so the wrapper deliberately does not add
`--address`/`--ca-cert`/`--tls-server-name` to it (nor to `server`,
`hsm-gateway` or `operator cloud-target`; the list is `LOCAL_COMMANDS` in
`templates/bvault-wrapper.sh.epp`). Every other command keeps the injection.

Output files go through the exchange directory `hsm_out_dir` (default
`/var/lib/bastionvault/hsm-out`, owner `bastionvault`, mode `0750`), which is
bind-mounted in the container at `/hsm-out`. Anything written there is on the
host and survives container restarts:

```sh
bvault operator hsm provision \
  --connector http://127.0.0.1:12345 \
  --out /hsm-out/hsm-a.json
# the attestation bundle (JSON, no secrets) is now
# /var/lib/bastionvault/hsm-out/hsm-a.json on the host
```

With no password argument, the command asks for the passwords on the TTY (the
wrapper allocates one when stdin/stdout are terminals), so nothing secret lands
in shell history or `ps`.

For non-interactive use (`--admin-password env:NAME`, `--factory-password
env:NAME`, `--admin hsm-a=env:NAME` on `operator hsm provision|bootstrap|node
add|repair`), list the variable names in Hiera and export them in the caller's
shell:

```yaml
bastionvault::cli_passthrough_env:
  - HSM_ADMIN_PW_A
  - HSM_ADMIN_PW_B
  - HSM_FACTORY_PW
```

```sh
export HSM_ADMIN_PW_A    # set it without echoing, e.g. read -rs HSM_ADMIN_PW_A
bvault operator hsm bootstrap --admin hsm-a=env:HSM_ADMIN_PW_A ...
```

Variables are forwarded **by name** (`podman exec --env NAME` with
`sudo --preserve-env=NAME`) and only when exported, so values never appear in
argv, logs or Puppet facts. `VAULT_TOKEN`/`BVAULT_TOKEN` are forwarded the same
way.

### HSM link TLS material (CA, gateway and node certificates)

The gateway link (TLS 1.3, PEM) needs one shared CA, a **gateway server**
certificate per HSM host and a **node client** certificate per node. Nothing in
BastionVault issues them, so the module ships a helper, `tools/bvault-hsm-pki`,
that you run on a **trusted workstation** (never on the servers). Puppet only
installs the finished files (`hsm_link_files`), so every node gets byte-identical
material from one CA, and `ca.key` never leaves the workstation.

Validity is enforced by the helper, not just defaulted: **CA 20 years**
(`7300` days), **certificates 5 years** (`1830` days); lower values are refused.
Keys are ECDSA P-256.

```sh
H=tools/bvault-hsm-pki
$H -d hsm-link init-ca                                   # ca.key (offline!) + ca.pem
# gateway cert: SAN = the host in the member's gateway = "https://<host>:8250" URL
$H -d hsm-link gateway hsm-a segbo1fpr0004.fgv.br        # DNS name; an IP is auto-detected
$H -d hsm-link gateway hsm-b segdc1fpr0005.fgv.br
# node client cert: the name is the DNS SAN and must equal the allowed_clients entry
$H -d hsm-link node segbo1fpr0004.fgv.br
$H -d hsm-link node segdc1fpr0005.fgv.br
$H -d hsm-link verify                                    # chain, EKU, SAN, key match, expiry
```

Then emit one Hiera snippet per server and encrypt it (it contains private keys):

```sh
$H -d hsm-link hiera segbo1 ca.pem hsm-a.pem hsm-a.key \
    segbo1fpr0004.fgv.br.pem segbo1fpr0004.fgv.br.key | eyaml encrypt ...   # -> data/nodes/<node>.yaml
```

```yaml
bastionvault::hsm_link_files:
  'ca.pem':
    content: |
      -----BEGIN CERTIFICATE----- ...
  'hsm-a.key':
    content: ENC[...]          # eyaml; or base64:/source: instead of content:
```

Each entry takes exactly one of `content`, `base64` or `source`, and is written
into `hsm_out_dir` (owner `bastionvault`; `*.key` is `0600`, everything else
`0644`). `ca.key` is rejected. The paths in `hsm_gateway_config_content`
(`tls_cert_file`, `tls_key_file`, `client_ca_file`) must point at these files.
The helper refuses to overwrite existing files, so re-run `init-ca` only when you
really want a new CA (it invalidates every certificate it issued). Run
`bash spec/pki/bvault_hsm_pki_test.sh` to exercise the helper.

### HSM pool topology (two YubiHSMs for the cluster)

`hsm_topology => 'pool'` makes both nodes share up to two devices. Each node
reaches the device on its own host by `connector` and the other host's device
through that host's `bvault hsm-gateway` (mTLS, see the PKI helper above). Pool
nodes keep per-device credentials in `hsm_credential_dir` instead of a password,
so `hsm_connector`, `hsm_password` and the object-id overrides are not used
(the server refuses them in a pool).

> Upstream status: the YubiHSM 2 path of the pool has not yet had its hardware
> validation (BastionVault T454 phase 7). Check before using it in production.

Example for a node that hosts `hsm-b` and reaches `hsm-a` on the peer:

```yaml
bastionvault::hsm_backend: yubihsm2
bastionvault::hsm_topology: pool
bastionvault::hsm_node_id: prd-0001          # also the link cert's DNS SAN
bastionvault::hsm_recovery: none             # explicit; 'shamir-ceremony' also valid
bastionvault::hsm_attestation_roots_file: /hsm-out/yubico-attestation.pem
bastionvault::hsm_members:
  hsm-b: { serial: '0036470560', connector: 'http://127.0.0.1:12345' }
  hsm-a: { serial: '0036470559', gateway: 'https://peer.example.org:8250' }
bastionvault::hsm_link:                      # container paths (hsm_out_dir is /hsm-out)
  ca_file:   /hsm-out/ca.pem
  cert_file: /hsm-out/prd-0001.pem
  key_file:  /hsm-out/prd-0001.key
```

The module renders the `hsm "yubihsm2" { topology = "pool" … member … link … }`
block, creates `hsm_credential_dir` (host side under `data_dir`, 0700) and
validates the combination at compile time (1–2 members; each with exactly one of
`connector`/`gateway`; a `link` whenever a gateway is used; `yubihsm2` only;
`hsm_node_id` required). The member name is the name you pass to
`bootstrap --bundle <name>=…`, and `serial` is the device serial in its bundle.

The Yubico attestation trust file (`hsm_attestation_roots_file`) is **yours to
supply**: download the YubiHSM attestation root and intermediates from Yubico,
check their fingerprints, concatenate them into one PEM and install it through
`hsm_link_files` (e.g. as `yubico-attestation.pem`). Without it every YubiHSM 2
attestation is refused.

Then, once per cluster and not by Puppet (it needs the admin passwords):

```sh
bvault operator hsm bootstrap --bundle hsm-a=/hsm-out/hsm-a.json \
    --bundle hsm-b=/hsm-out/hsm-b.json --admin hsm-a --admin hsm-b
bvault operator init
```

The gateway certificate's SAN must equal the host in the peer's
`gateway = "https://<host>:8250"`, and each node's link certificate needs a DNS
SAN equal to its `hsm_node_id`, which is also what the gateway's
`allowed_clients` lists.

### HSM gateway service

With `hsm_backend => 'yubihsm2'` the module also runs `bvault hsm-gateway` as its
own rootless Quadlet service, `bastionvault-hsm-gateway.service`, from the same
image (`hsm_gateway_enable`, default `true`). It runs with host networking
(it listens on the port in your `hsm-gateway.hcl`, normally 8250, and forwards to
the connector on loopback), mounts `hsm-gateway/` and `hsm_out_dir` read-only,
and has `Restart=always`, so it comes back after a crash and starts at boot
through the service user's linger. The server container is not touched when only
the gateway changes.

Puppet restarts the gateway when `hsm-gateway.hcl`, any file in `hsm_link_files`
(the gateway certificate and key, the CA) or the unit changes, because it reads
them only at start. Open the gateway port between the nodes (`frwRule::ports`).

```sh
sudo -u bastionvault env XDG_RUNTIME_DIR=/run/user/$(id -u bastionvault) systemctl --user status bastionvault-hsm-gateway
sudo -u bastionvault env XDG_RUNTIME_DIR=/run/user/$(id -u bastionvault) journalctl --user -u bastionvault-hsm-gateway -n 50
```

### HA cluster with the mock

Each node runs its own mock "device", and the wrapped KEK is bound to the
wrapping device's identity **and** the `node_id`. So to unseal a cluster off the
mock, every node must present **byte-identical device material** under a
**shared `node_id`** (this mirrors a real YubiHSM shared-wrap-key domain; true
per-node enrollment is not yet wired in the server). The module enforces both:

1. Provision once — start one node with `hsm_backend => 'mock'`, let it write
   `mock-hsm.json`, then `bvault operator init`.
2. Base64 that file into Hiera/eyaml and pin it on **every** node, with the
   **same** `hsm_node_id`:

```puppet
class { 'bastionvault':
  mode                   => 'ha',
  # ... nodes / node_id as usual ...
  hsm_backend            => 'mock',
  hsm_node_id            => 'hml',                       # SAME on all nodes
  hsm_mock_state_base64  => Sensitive($mock_hsm_b64),    # SAME on all nodes
}
```

The seal record replicates over Raft; peers unwrap the shared KEK with their
identical device and auto-unseal. Puppet fails compilation if `hsm_node_id` or
the pinned material is missing in HA + mock.

### Checking status

`bvault-ctl hsm-status` (added to the host helper) proxies to
`bvault operator hsm status` — reporting seal type, backend, device serial,
cluster epoch and enrolled-node count. It needs a login token, so run
`bvault login ...` first.

## MCP endpoint

Set `mcp_enabled` to render an `mcp` block in `config.hcl`. It is off by
default, and the block is then omitted entirely.

```yaml
bastionvault::mcp_enabled: true
bastionvault::mcp_canonical_url: "https://bv.example.org:4200/v2/mcp"
```

renders:

```hcl
mcp {
  enabled       = true
  canonical_url = "https://bv.example.org:4200/v2/mcp"
}
```

`mcp_canonical_url` is optional (`Stdlib::HTTPSUrl`); when undef the
`canonical_url` line is left out.

### Brokered sessions

`mcp_brokered_sessions_enabled` (default false, needs `mcp_enabled`) renders
the server-side switch that lets MCP agents open sessions to resources, e.g.
`bv_resource_ssh_exec`:

```yaml
bastionvault::mcp_brokered_sessions_enabled: true
bastionvault::mcp_brokered_sessions_protocols: ["ssh"]        # default; ssh, web, rdp
bastionvault::mcp_brokered_sessions_allowed_target_cidrs: ["10.0.0.0/8"]  # optional
```

renders, inside the `mcp` block:

```hcl
  brokered_sessions {
    enabled   = true
    protocols = ["ssh"]
    allowed_target_cidrs = ["10.0.0.0/8"]
  }
```

Leave `allowed_target_cidrs` undef to keep the server default (RFC 1918 +
`fc00::/7`). Requires BastionVault server v0.44.37 or later. The server also
needs the runtime switch `sys/mcp/config` `brokered_sessions_enabled = true`
(sudo, off by default) and a `connect_allowed` grant on the agent's binding;
this module manages neither.

## OIDC login (SSO)

Set `oidc_enabled` to install `/srv/scripts/bastionvault/oidc-configure`, a
helper that enables the OIDC auth method and writes its provider config and one
role. The OIDC method is runtime state in the vault (not a `config.hcl` key) and
writing it needs a token, which this module never holds — so Puppet only
renders the helper (and the client secret, root-only at
`${config_dir}/oidc-client-secret`); an operator runs it once:

```yaml
bastionvault::oidc_enabled: true
bastionvault::oidc_discovery_url: "https://idp.example.org/sso/oauth/<id>"
bastionvault::oidc_client_id: "my-client-id"
bastionvault::oidc_client_secret: ENC[PKCS7,...]   # eyaml, Sensitive
bastionvault::oidc_allowed_redirect_uris:
  - "https://bv.example.org:4200/v1/auth/oidc/callback"
bastionvault::oidc_role_policies: ["default"]
```

```bash
bvault login ...                                 # a token allowed on sys/auth and auth/oidc/*
sudo /srv/scripts/bastionvault/oidc-configure    # idempotent; re-run after changing Hiera
```

The secret is piped to the CLI over stdin (`oidc_client_secret=-`), never put on
a command line. Role knobs: `oidc_role_name`, `oidc_role_policies`,
`oidc_role_user_claim`, `oidc_role_groups_claim`, `oidc_role_bound_audiences`
(default: the client id), `oidc_role_bound_claims`, `oidc_role_claim_mappings`,
`oidc_role_token_ttl_secs`. Every redirect URI must also be registered at the IdP.

## TLS material

The module accepts cert/key material for **three** independent TLS endpoints:

| Endpoint              | Purpose                                  | In-container path                |
| --------------------- | ---------------------------------------- | -------------------------------- |
| Listener (API)        | The public HTTPS API on `$listen_port`   | `/etc/bvault/tls/server.{crt,key}` |
| Cluster Raft          | hiqlite Raft channel (HA only)           | `/etc/bvault/tls/raft.{crt,key}` |
| Cluster hiqlite API   | hiqlite internal API channel (HA only)   | `/etc/bvault/tls/cluster-api.{crt,key}` |

For each endpoint you can supply the cert and key in any of these forms
(highest precedence first):

1. **`*_content`** — literal PEM string.
2. **`*_base64`** — base64-encoded PEM (decoded on the agent). Convenient
   for Hiera/eyaml where multi-line PEM blocks are awkward.
3. **`*_source`** — Puppet file `source` URI (**listener only**).
4. **`*_self_signed`** *(listener only)* — generate a self-signed pair on
   first run via `openssl`. Enabled by default.

Keys accept `Sensitive[String]` so they are not echoed in catalogs or
diffs.

### Listener parameters

| Parameter            | Type                                      | Notes |
| -------------------- | ----------------------------------------- | ----- |
| `tls_cert_content`   | `Optional[String]`                        | Literal PEM. |
| `tls_cert_base64`    | `Optional[String]`                        | Base64-encoded PEM. |
| `tls_cert_source`    | `Optional[String]`                        | Puppet `source` URI (e.g. `puppet:///modules/profile/bvault/server.crt`). |
| `tls_key_content`    | `Optional[Sensitive[String]]`             | Literal PEM. |
| `tls_key_base64`     | `Optional[Variant[Sensitive[String], String]]` | Base64-encoded PEM. |
| `tls_key_source`     | `Optional[String]`                        | Puppet `source` URI. |
| `tls_self_signed`    | `Boolean` (default `true`)                | Generate via openssl when no cert/key is supplied. |
| `tls_self_signed_reissue` | `Boolean` (default `false`)          | Reissue the self-signed cert when an expected SAN is missing (restarts the service; see [Reissuing the node certificate](#reissuing-the-node-certificate)). |
| `cluster_peer_certs` | `Optional[Hash[String, String]]`          | `fqdn => PEM` of every cluster member's `server.crt`; builds the `bvault` trust bundle (see [Cluster trust bundle](#cluster-trust-bundle-for-bvault-cluster-health)). |

### Cluster Raft parameters (HA only)

| Parameter                         | Type                                      |
| --------------------------------- | ----------------------------------------- |
| `cluster_tls_raft_disable`        | `Boolean` (default `false`)               |
| `cluster_tls_raft_no_verify`      | `Boolean` (default `false`) — skip peer cert verification (`tls_raft_no_verify`) |
| `cluster_raft_heartbeat_interval_ms`   | `Optional[Integer[100, 60000]]` (default `undef`) — `raft_heartbeat_interval_ms`; BastionVault default 500 |
| `cluster_raft_election_timeout_min_ms` | `Optional[Integer[1]]` (default `undef`) — `raft_election_timeout_min_ms`; default 1500, must be >= 3 x heartbeat |
| `cluster_raft_election_timeout_max_ms` | `Optional[Integer[1, 300000]]` (default `undef`) — `raft_election_timeout_max_ms`; default 3000, must be > the minimum |
| `cluster_raft_allow_aggressive_timeouts` | `Boolean` (default `false`) — renders `raft_allow_aggressive_timeouts = true`; required for heartbeat < 500 or election minimum < 1500 |
| `cluster_tls_raft_cert_content`   | `Optional[String]`                        |
| `cluster_tls_raft_cert_base64`    | `Optional[String]`                        |
| `cluster_tls_raft_key_content`    | `Optional[Sensitive[String]]`             |
| `cluster_tls_raft_key_base64`     | `Optional[Variant[Sensitive[String], String]]` |
| `cluster_tls_raft_cert`           | `Optional[Stdlib::Absolutepath]` — in-container path override |
| `cluster_tls_raft_key`            | `Optional[Stdlib::Absolutepath]` — in-container path override |

#### Raft timing on a lossy link

Symptom: the log shows `Cluster lost quorum` many times an hour, together with
`timeout after 500ms when AppendEntries`, while nodes, clocks and NICs look
healthy. The Raft heartbeat (500 ms by default) is also the time-to-live of each
AppendEntries call, so two TCP retransmissions (200 ms, then 400 ms) already
exceed it. **Fix the network path first**; raise the timeouts only if the loss
cannot be removed.

Reference values for a lossy two-site link:

```puppet
class { 'bastionvault':
  cluster_raft_heartbeat_interval_ms   => 2000,
  cluster_raft_election_timeout_min_ms => 6000,
  cluster_raft_election_timeout_max_ms => 12000,
}
```

- Each parameter left `undef` renders no line, so BastionVault's default applies and
  existing nodes' `config.hcl` is unchanged. Setting the heartbeat requires both
  election values; the catalog fails otherwise (min >= 3 x heartbeat, max > min,
  and nothing below 500 / 1500 without the aggressive flag).
- Use the **same values on every node**.
- `config.hcl` changes do not by themselves restart the server container in this
  module; the new values take effect on the next restart of `bastionvault.service`.
  Because a restart takes the node out of the cluster, apply and restart **one node,
  then the other**, never both at once.
- This does not give a two-node cluster any fault tolerance: losing either node
  still loses quorum.
- Requires a BastionVault build that includes T479 (the first build containing
  T479; the version number is not yet known).

When you supply content or base64, the module writes the file under
`$tls_dir` and config.hcl is rendered to point at the corresponding
in-container path. The path overrides are only needed if you mount the
material in yourself.

### Cluster hiqlite API parameters (HA only)

Same shape as Raft: `cluster_tls_api_disable`,
`cluster_tls_api_no_verify`,
`cluster_tls_api_cert_content`, `cluster_tls_api_cert_base64`,
`cluster_tls_api_key_content`, `cluster_tls_api_key_base64`,
`cluster_tls_api_cert`, `cluster_tls_api_key`.

### Host CA bundle auto-mount

When `mount_host_ca_bundle` is `true` (default) the module bind-mounts the
host CA trust bundle read-only into the container so the in-container TLS
stack trusts the same roots as the host (corporate CAs added via
`update-ca-trust`, etc.).

| Parameter              | Type                              | Default |
| ---------------------- | --------------------------------- | ------- |
| `mount_host_ca_bundle` | `Boolean`                         | `true`  |
| `host_ca_bundle_path`  | `Optional[Stdlib::Absolutepath]`  | auto → `/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem` |

The bundle is mounted at both `/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem`
and `/etc/ssl/certs/ca-certificates.crt` so software looking for either
location finds it. The mount uses the lowercase `:z` SELinux flag
(shared label) so it does not steal the label from other host consumers.

### Adding extra CAs to the trust store

When bvault TLS material (listener cert, Raft cert, hiqlite API cert) is
signed by a private CA that the host does not trust yet, peer TLS
verification fails. The `extra_ca_certs` parameter installs additional
CA certificates into the host trust store and rebuilds the bundle via
`update-ca-trust extract`. Because the bundle is bind-mounted into the
container, the new CA is trusted on both sides. The service is restarted
when the bundle changes.

```puppet
class { 'bastionvault':
  extra_ca_certs => {
    'internal-root' => { source => 'puppet:///modules/profile/ca/internal-root.crt' },
    'raft-issuer'   => { base64 => lookup('bastionvault::raft_issuer_ca_b64') },
    'inline-ca'     => { content => "-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----\n" },
  },
}
```

Each entry accepts exactly one of `content` (literal PEM), `base64`
(base64-encoded PEM), or `source` (Puppet `source` URI). The anchor file
lands at `/etc/pki/ca-trust/source/anchors/bvault-<name>.crt`.

### Example: base64 PEM via Hiera + eyaml

`eyaml encrypt -s "$(base64 -w0 server.key)"` produces an
`ENC[PKCS7,...]` envelope you can paste into Hiera. hiera-eyaml decrypts
it on the puppetserver at compile time:

```yaml
# data/nodes/bvault-01.example.com.yaml
bastionvault::tls_cert_base64: >
  LS0tLS1CRUdJTiBDRVJUSUZJQ0FURS0tLS0tCk1JSUR...
bastionvault::tls_key_base64: >
  ENC[PKCS7,MIIBiQYJKoZIhvcNAQcDoIIBejCCAXYC...]

bastionvault::cluster_tls_raft_cert_base64: >
  LS0tLS1CRUdJTiBDRVJUSUZJQ0FURS0tLS0tCk1JSUR...
bastionvault::cluster_tls_raft_key_base64: >
  ENC[PKCS7,MIIBiQYJKoZIhvcNAQcDoIIBejCCAXYC...]

bastionvault::cluster_tls_api_cert_base64: >
  LS0tLS1CRUdJTiBDRVJUSUZJQ0FURS0tLS0tCk1JSUR...
bastionvault::cluster_tls_api_key_base64: >
  ENC[PKCS7,MIIBiQYJKoZIhvcNAQcDoIIBejCCAXYC...]
```

The module decodes the base64, writes the PEM files under
`$tls_dir` with the right ownership and `0600` / `0644` modes, and points
`config.hcl` at the in-container paths automatically.

### Verify name for the server-node `bvault` wrapper

On a server node the wrapper connects to `https://127.0.0.1:<port>` and passes
`--tls-server-name=<name>` so rustls checks the certificate against `<name>`.
Precedence: `--tls-server-name` flag > `VAULT_TLS_SERVER_NAME` > Hiera
`bastionvault::cli_tls_server_name` > the default.

The default is chosen by the wrapper on every call, from the serving
certificate on the host (`$tls_dir/server.crt`):

1. the lowercased host FQDN (`hostname -f`), when it is a DNS SAN on the
   certificate;
2. otherwise `localhost`, when that is a DNS SAN on the certificate;
3. otherwise the FQDN anyway. The command then fails with `NotValidForName`
   and the wrapper's stderr hint names the FQDN. The same happens when the
   caller cannot read the certificate (not root and not in the service group)
   or `openssl` is missing.

The check only selects which name must match; the certificate is still
verified against `--ca-cert`. A name given by flag, environment or Hiera is
used as is. Set the Hiera value only when the certificate carries neither the
FQDN nor `localhost`:

```yaml
bastionvault::cli_tls_server_name: vault.example.org
```

#### What is on the certificate

The module's self-signed certificate lists, by default, the FQDN and the short
hostname (both lowercased), `localhost`, `127.0.0.1` and the primary IPv4. The
names are read from the `networking` facts **in the Puppet run that generates
the certificate, and the certificate is never reissued afterwards**. An
existing certificate can therefore differ from that list:

- generated by a module release before 0.25.0: no `localhost`, no `127.0.0.1`;
- generated while the host's FQDN did not resolve (the `fqdn` fact was
  `localhost` or the bare hostname): no FQDN;
- generated on a host that reports its name in uppercase, before the names
  were lowercased: uppercase DNS SANs (they still match, DNS names are
  case-insensitive).

A certificate supplied through `tls_cert_*` is outside the module's control:
its SAN list comes from whoever issued it (e.g. the vault PKI role).

To reissue the self-signed certificate, set `tls_self_signed_reissue: true`
(see [Reissuing the node certificate](#reissuing-the-node-certificate)), or
remove `server.crt` and `server.key` from `$tls_dir`, run Puppet and restart
the service. The module does not do
this by itself because the certificate is also a trust anchor: the wrapper and
every `bastionvault::client` configured with `ca_cert_*` pin it, and a new
certificate breaks those clients until they receive it.

### Cluster trust bundle for `bvault cluster health`

Every node of an HA cluster normally has its own self-signed certificate, and
the `bvault` wrapper trusts only the local `server.crt`. `bvault cluster
health` probes every member, so the other nodes fail with
`InvalidCertificate(UnknownIssuer)` and show as `unreachable` even though Raft
is healthy. That is a missing **trust anchor**, not a name problem:
`VAULT_TLS_SERVER_NAME` does not help.

Give each node the certificates of all members through Hiera (explicit and
auditable; the module has no PuppetDB/exported-resources peer discovery, only
the explicit `nodes` list):

```yaml
bastionvault::cluster_peer_certs:
  segbo1fpr0004.fgv.br: |
    -----BEGIN CERTIFICATE-----
    ...
    -----END CERTIFICATE-----
  segdc1fpr0005.fgv.br: |
    -----BEGIN CERTIFICATE-----
    ...
  segdc1fpr0007.fgv.br: |
    -----BEGIN CERTIFICATE-----
    ...
```

Put the same hash on all nodes (list the local node too; a duplicate of the
local certificate in the bundle is harmless). Get each PEM from the node:
`cat /srv/application-config/bastionvault/tls/server.crt` (public data).

What the module does:

- every value must be exactly **one** PEM `CERTIFICATE` block; a private key, a
  chain or garbage fails the catalog (`cluster_peer_certs['<fqdn>'] is not a
  single PEM CERTIFICATE block`);
- writes `$tls_dir/cluster-peers.pem` (the peers, sorted by FQDN) and, on the
  agent, `$tls_dir/cluster-ca-bundle.pem` = this node's own `server.crt`
  followed by the peers (rebuilt when either changes). `$tls_dir` is already
  bind-mounted read-only at `/etc/bvault/tls`, so no restart is needed;
- the wrapper passes `--ca-cert=/etc/bvault/tls/cluster-ca-bundle.pem` instead
  of `server.crt`. Nothing is skipped or relaxed (no `--insecure`, no
  skip-verify): the bundle only adds explicit trust anchors;
- without `cluster_peer_certs` nothing changes: only the local `server.crt` is
  trusted, and single-node installs are unaffected.

#### Known limitation: one verify name for every node (CLI, not the module)

`bvault cluster health` builds each probe client with the same
`--tls-server-name` (`build_client_at` in the CLI applies the one value to
every URL: it connects to the peer's address and verifies against that single
name). The wrapper cannot give each peer its own name. So, after the trust
anchors are fixed, a peer is checked against the *local* node's verify name,
and fails with `NotValidForName` unless that name is on the peer's certificate
too. Per-peer names need a CLI change (out of scope here).

Workaround: pick a name present on **every** cluster certificate. `localhost`
is on every certificate this module has issued since 0.25.0 (the default SANs
are FQDN, short name, `localhost`, `127.0.0.1`, primary IP), so once all
certificates carry it:

```yaml
bastionvault::cli_tls_server_name: localhost
```

A certificate that lacks `localhost` (older module release, or issued while the
FQDN did not resolve) must be reissued first, see below. Verify the names with
`openssl x509 -in server.crt -noout -text | grep -A1 'Subject Alternative'`
and, for a single call, `BVAULT_TLS_DEBUG=1 bvault cluster health`.

#### Reissuing the node certificate

An existing self-signed certificate is never replaced by default (the exec is
guarded by `creates`). To bring it in line with the expected SANs (lowercase
FQDN, short name, `localhost`, `127.0.0.1`, primary IP; or your
`tls_self_signed_san`), set on that node:

```yaml
bastionvault::tls_self_signed_reissue: true
```

The module then compares the SANs on disk with the expected ones on every run
and reissues the pair **only if one is missing**. Because the key changes, the
reissue restarts the container (brief downtime on that node) and breaks every
peer's pinned copy until it is updated. Order, one node at a time:

1. Do it in a maintenance window; in an HA cluster restart nodes one by one and
   keep a quorum (e.g. never two of three at once).
2. On the node: set `tls_self_signed_reissue: true`, run Puppet. It generates
   the new `server.crt`/`server.key` and restarts the service.
3. Copy the new `server.crt` into `bastionvault::cluster_peer_certs` (Hiera) for
   **all** nodes, including that node's own entry, and run Puppet on all of
   them: the bundles are rebuilt without a restart. Until then peers report
   `UnknownIssuer` for that node.
4. Update every `bastionvault::client` / copy that pins the old certificate.
5. Set `tls_self_signed_reissue` back to `false` (it is idempotent once the
   SANs match, but off is the safe default).

To control the certificate yourself instead (e.g. one issued by the vault PKI
role), supply it via `tls_cert_content`/`tls_cert_source` + `tls_key_*`; the
reissue option then does not apply. A future internal CA (FGV) would remove
this whole per-node pinning: one CA certificate in the trust path replaces the
peer list, and certificates can be renewed without touching other nodes.

### Troubleshooting: `NotValidForName`

```
InvalidCertificate(NotValidForNameContext { expected: DnsName("node.example.org"),
  presented: ["localhost", "NODE", IpAddress(10.0.0.5)] })
```

The wrapper verified the certificate against a name the certificate does not
carry (`expected`). The wrapper prints a hint on stderr naming that name when a
command fails.

On a server node the wrapper avoids this by itself when the certificate
carries the FQDN or `localhost` (see above), so the error means the certificate
has neither, the wrapper could not read it, or a name was forced by flag,
environment or Hiera. Fix it one of two ways:

1. **Use a name the certificate has**: set `cli_tls_server_name` (server
   nodes) or `tls_server_name` (`bastionvault::client`) in Hiera to one of the
   `presented` names, or for a single call
   `VAULT_TLS_SERVER_NAME=localhost bvault status`.
2. **Reissue the server certificate** with the FQDN (and `localhost` /
   `127.0.0.1`) in its SAN list, then redistribute it to every client that
   pins it.

Do not work around it with `VAULT_SKIP_VERIFY` / `--tls-skip-verify`: that
disables certificate verification entirely.

## Client-only install (`bastionvault::client`)

For EL hosts that only need the `bvault` CLI to talk to a remote BastionVault
server — no container, no service, none of the server plumbing. For Windows
workstations, see [`bastionvault::windows`](#windows-workstations-bastionvaultwindows)
instead. The class does three things:

1. **Installs the CLI** — the upstream `bastionvault` RPM, which ships
   `/usr/bin/bvault` plus a manpage and bash/zsh/fish completions.
2. **Places the trust anchor** — the server's CA (or self-signed serving
   cert) at `/etc/bvault/ca.pem`, a path the CLI natively auto-discovers.
3. **Configures the default server** — a wrapper at `/usr/local/bin/bvault`
   that injects `--address` / `--ca-cert` / `--tls-server-name`, so
   `bvault status` "just works" for every user on the host.

The wrapper is what makes configuration stick: the bvault binary does
**not** read `VAULT_ADDR` from the environment, and older releases ignore
`VAULT_TLS_SERVER_NAME` too (newer releases bind it, like `VAULT_CACERT`),
so the address and name arrive as `--address` / `--tls-server-name` flags
on every call. The wrapper handles both binary generations. `/usr/local/bin`
precedes `/usr/bin` on the default EL PATH, so the wrapper shadows the
packaged binary transparently; `bvault --version`, `bvault --help`, and
group-only invocations (`bvault operator`) pass through untouched.

Do **not** include `bastionvault::client` on a node that also includes
the server class: the server already ships its own podman-exec wrapper at
`/usr/local/bin/bvault`, and the catalog will fail with a duplicate File
declaration. Server nodes get their CLI through `bastionvault::cli`
automatically.

### Quick start

```puppet
class { 'bastionvault::client':
  server_url     => 'https://vault.example.com:4200',
  ca_cert_base64 => lookup('vault_ca_b64'),   # or ca_cert_content / ca_cert_source
}
```

Or, Hiera-driven (the usual roles/profiles shape):

```puppet
# profile::bvault_client
include bastionvault::client
```

```yaml
# data/common.yaml (the CA cert is public material — plain base64 is fine)
bastionvault::client::server_url: 'https://vault.example.com:4200'
bastionvault::client::ca_cert_base64: >
  LS0tLS1CRUdJTiBDRVJUSUZJQ0FURS0tLS0tCk1JSUR...
```

To produce the base64 blob from the server host (the module publishes the
serving cert world-readable under `$tls_dir`):

```sh
base64 -w0 /srv/application-config/bastionvault/tls/server.crt
```

`server_url` may also be a bare cluster DNS name — the CLI then runs
SRV-based discovery (`_bvault._tcp.<name>` plus `/sys/health` scoring) to
pick a healthy HA node:

```yaml
bastionvault::client::server_url: 'vault.example.com'
```

### Package delivery options

By default the class installs the `bastionvault` package from whatever
repos the host already has. Two alternatives:

```puppet
# From a module-managed yum repository:
class { 'bastionvault::client':
  server_url   => 'https://vault.example.com:4200',
  manage_repo  => true,
  repo_baseurl => 'https://repo.example.com/bastionvault/el9',
  repo_gpgkey  => 'https://repo.example.com/bastionvault/RPM-GPG-KEY',
}

# From a direct RPM URL (dnf installs it and resolves dependencies):
class { 'bastionvault::client':
  server_url     => 'https://vault.example.com:4200',
  package_source => 'https://github.com/ffquintella/BastionVault/releases/download/v0.9.0/bastionvault-0.9.0-1.x86_64.rpm',
}
```

Set `manage_package => false` when the binary arrives by other means
(baked image, other packaging) and you only want the CA + wrapper.

### How settings are resolved at run time

The wrapper never overrides anything the operator set explicitly. Per
setting, first match wins:

| Setting             | 1. flag                                        | 2. environment                               | 3. Puppet                | 4. fallback                              |
|---------------------|------------------------------------------------|----------------------------------------------|--------------------------|------------------------------------------|
| server address      | `--address`                                    | `BVAULT_ADDR`, `VAULT_ADDR`                  | `$server_url`            | binary default (`https://127.0.0.1:8200`) |
| trust anchor        | `--ca-cert` / `--ca-path` / `--tls-skip-verify`| `VAULT_CACERT` / `VAULT_CAPATH` / `VAULT_SKIP_VERIFY` | `$ca_cert_path` (if the file exists) | CLI auto-discovery (`~/.bvault/ca.pem`, `/etc/bvault/ca.pem`) |
| SNI / verify name   | `--tls-server-name`                            | `VAULT_TLS_SERVER_NAME` (wrapper injects it as the flag; newer binaries also read it natively) | `$tls_server_name` (server nodes: `$cli_tls_server_name`, default the host FQDN) | hostname from the address                |

Login tokens need no plumbing: `bvault login` persists the token to
`~/.vault-token` (or `$BVAULT_TOKEN_FILE`) per invoking user, and later
invocations read it back automatically.

### First use on a client host

```sh
bvault status            # reachability + seal status of the remote server
bvault login ...         # token is persisted to ~/.vault-token
bvault secrets list      # any CLI command now targets the configured server
```

### Parameters

| Parameter          | Default                  | Purpose                                                            |
|--------------------|--------------------------|--------------------------------------------------------------------|
| `server_url`       | `undef`                  | Server URL, or bare cluster name for SRV discovery. `undef` = no `--address` injection. |
| `manage_package`   | `true`                   | Install the CLI package.                                           |
| `package_name`     | `'bastionvault'`         | Package name.                                                      |
| `package_ensure`   | `'installed'`            | `installed`, `latest`, or a pinned version.                        |
| `package_source`   | `undef`                  | Path/URL of an RPM file to install directly.                       |
| `manage_repo`      | `false`                  | Manage a yumrepo for the package (requires `repo_baseurl`).        |
| `repo_baseurl`     | `undef`                  | Base URL of the yum repository.                                    |
| `repo_gpgkey`      | `undef`                  | GPG key URL for the repository.                                    |
| `repo_gpgcheck`    | `true`                   | Enable GPG verification.                                           |
| `ca_cert_content`  | `undef`                  | Literal PEM trust anchor (precedence: content > base64 > source).  |
| `ca_cert_base64`   | `undef`                  | Base64-encoded PEM (single Hiera-friendly line).                   |
| `ca_cert_source`   | `undef`                  | Puppet file `source` URI for the cert.                             |
| `ca_cert_path`     | `'/etc/bvault/ca.pem'`   | Where the trust anchor is written.                                 |
| `tls_server_name`  | `undef`                  | SNI/verification name when the address differs from the cert SAN. Must be a SAN on the server cert. |
| `manage_wrapper`   | `true`                   | Manage the `/usr/local/bin` wrapper.                               |
| `wrapper_path`     | `'/usr/local/bin/bvault'`| Wrapper location.                                                  |
| `binary_path`      | `'/usr/bin/bvault'`      | Packaged binary the wrapper execs.                                 |

## Windows workstations (`bastionvault::windows`)

The Windows counterpart to `bastionvault::client`. It registers a Chocolatey
source pointing at the NuGet repository that carries the BastionVault
packages, then installs the `bvault` CLI and the desktop GUI from it.

Scope is deliberately install-only — no wrapper script, no CA trust anchor,
no server. Client configuration on Windows is left to the packages and to
the operator.

### Quick start

```puppet
# profile::bvault_workstation
class { 'bastionvault::windows':
  repo_url      => 'https://nexus.example.com/repository/choco-hosted/',
  repo_priority => 1,
}
```

That produces:

- a Chocolatey source named `bastionvault` at the given feed,
- Yubico's `ykman` (YubiKey Manager CLI) installed from Chocolatey's
  configured sources, ahead of the client,
- `bastionvault-cli` installed from the feed,
- `bastionvault-gui` installed from it, ordered after the client.

`repo_priority => 1` makes the internal feed authoritative; the default `0`
means "no priority", which lets the public community feed compete on equal
footing for the same package IDs.

### `ykman` (YubiKey Manager)

BastionVault's Windows client and GUI use hardware-token-backed auth/unseal
flows that depend on Yubico's `ykman` CLI being present. This class installs
it from the `yubikey-manager` Chocolatey package by default, ahead of the
`bvault` CLI.

Because `ykman` is a generic dependency that a site profile, another
BastionVault-adjacent module, or the base image itself might *also* need to
install, it's declared with stdlib's `ensure_packages()` rather than a plain
`package` resource. If a `Package['yubikey-manager']` (or whatever
`ykman_package_name` is set to) is already declared elsewhere in the
catalog, this class detects it and skips its own declaration instead of
failing to compile with a duplicate-resource error — the existing
declaration wins, and the CLI install is still ordered after it.

Set `manage_ykman => false` if you'd rather manage `ykman` entirely outside
this module (e.g. baked into the image, or pinned centrally by a site
profile) — the class will neither declare it nor add the ordering edge.

```puppet
class { 'bastionvault::windows':
  repo_url => 'https://nexus.example.com/repository/choco-hosted/',
  manage_ykman => false, # already handled by profile::yubikey
}
```

### Chocolatey itself

Chocolatey is assumed to be present already, managed by the site's baseline
profile. Set `manage_chocolatey => true` to have this class pull in
puppetlabs/chocolatey's bootstrap instead — but note the stock bootstrap
reaches out to the public community feed, which is usually the opposite of
what a site running an internal NuGet mirror wants.

### Authenticated feeds

```puppet
class { 'bastionvault::windows':
  repo_url      => 'https://packages.example.com/nuget/windows/',
  repo_user     => 'svc_puppet',
  repo_password => Sensitive(lookup('choco_feed_password')),
  client_ensure => '0.12.3',
  gui_ensure    => '0.12.3',
}
```

Both packages are installed with `--source bastionvault` (the *source name*,
not the raw URL) so the credentials stored against the registered source
apply. Override with `package_source` if you need a different feed for the
package install than the one being registered.

Chocolatey cannot read a configured source password back, so once
`repo_password` is set the `chocolateysource` resource reports a change on
every Puppet run. This is a limitation of the upstream type, not of this
module.

### A UNC package share works too

`repo_url` accepts a UNC or local path as well as an HTTP(S) feed:

```puppet
class { 'bastionvault::windows':
  repo_url => '\\\\fileserver\\choco',
}
```

### Parameters

| Parameter             | Default                   | Purpose                                                            |
|-----------------------|---------------------------|--------------------------------------------------------------------|
| `repo_url`            | *(required)*              | NuGet/Chocolatey feed URL, or UNC/local package share.             |
| `manage_repo`         | `true`                    | Register `repo_url` as a Chocolatey source.                        |
| `repo_name`           | `'bastionvault'`          | Name the source is registered under; also the default `--source`.  |
| `repo_priority`       | `0`                       | Source priority; lower wins, `0` means unprioritized.              |
| `repo_user`           | `undef`                   | Username for an authenticated feed.                                |
| `repo_password`       | `undef`                   | Password for an authenticated feed, wrapped in `Sensitive`.        |
| `manage_chocolatey`   | `false`                   | Include the `chocolatey` class to bootstrap Chocolatey first.      |
| `client_package_name` | `'bastionvault-cli'`      | Chocolatey package ID of the `bvault` CLI.                         |
| `gui_package_name`    | `'bastionvault-gui'`      | Chocolatey package ID of the desktop GUI.                          |
| `client_ensure`       | `'installed'`             | `installed`, `latest`, or a pinned version for the CLI.            |
| `gui_ensure`          | `'installed'`             | `installed`, `latest`, or a pinned version for the GUI.            |
| `package_source`      | `undef`                   | Override the `--source` value (defaults to `repo_name`, or `repo_url` when `manage_repo` is false). |
| `install_options`     | `[]`                      | Extra flags for `choco install`, e.g. `['--ignore-checksums']`.    |
| `manage_ykman`        | `true`                    | Install `ykman` via `ensure_packages()`, ordered ahead of the CLI. Safe to combine with other modules managing the same package. |
| `ykman_package_name`  | `'yubikey-manager'`       | Chocolatey package ID of YubiKey Manager.                          |
| `ykman_ensure`        | `'installed'`             | `installed`, `latest`, or a pinned version for `ykman`.            |
| `ykman_package_source`| `undef`                   | `--source` for `ykman` only; defaults to Chocolatey's configured sources rather than `package_source`. |

## Development

```sh
bundle install
bundle exec rake test     # validate + lint + spec
```

Author: Felipe Quintella
License: Apache-2.0
