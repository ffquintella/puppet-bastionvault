# @summary Install and run BastionVault server rootlessly via Podman Quadlet.
#
# Orchestrates the install -> user -> selinux -> config -> cgroups -> service
# chain. See docs/specs.md for the full design. Initialization and unseal
# are intentionally NOT performed by this module; the operator runs
# `bvault operator init` / `unseal` interactively after first start.
#
# @param registry        OCI registry hostname (no path component).
# @param image_account   Optional account/org path segment. Empty means none.
# @param image_name      Image name. Defaults to `bastionvault`.
# @param image_tag       Image tag (pinned).
# @param registry_username Optional login for `$registry`. When set together with
#   `registry_password`, the module writes a podman auth file for the service
#   user (`~/.config/containers/auth.json`, 0600) so the rootless pull of a
#   private image succeeds. Both or neither must be set.
# @param registry_password Password/token for `registry_username` (Sensitive, via
#   eyaml). Never rendered in diffs or logs.
# @param listen_port     Host-side TCP port published for the API listener.
# @param container_port  In-container API listener port.
# @param listen_address  Bind address inside the container.
# @param tls_disable     Disable TLS on the API listener (NOT recommended).
# @param network_mode    Container network backend. `host` (default) shares the
#   host network namespace: there is no pasta/slirp4netns user-mode translation
#   layer, so the passt flow-table socket leak that exhausts the ephemeral port
#   range under long-lived peer connections (HA Raft/hiqlite) cannot occur, and
#   the server reaches host-local services such as ferrogate directly over
#   loopback. With `host` the listener binds `listen_port` on the host directly
#   and no `PublishPort` mapping is emitted. `pasta` / `slirp4netns` select the
#   legacy rootless user-mode network stack with `PublishPort` mappings — only
#   appropriate for short-lived connection patterns or when host-namespace
#   sharing is unacceptable.
# @param data_dir        Host path for persistent data.
# @param config_dir      Host path for the rendered config.hcl.
# @param tls_dir         Host path for TLS material.
# @param log_dir         Host path bind-mounted into the container at /var/log/bvault.
# @param backup_dir      Host path bind-mounted into the container at /backups.
# @param cli_passthrough_env Names of environment variables the `bvault` wrapper
#   forwards into the container when the caller has exported them, e.g.
#   `['HSM_ADMIN_PW_A', 'HSM_ADMIN_PW_B', 'HSM_FACTORY_PW']` for
#   `--admin-password env:HSM_ADMIN_PW_A`. Forwarded BY NAME (`podman exec --env
#   NAME` + `sudo --preserve-env=NAME`), so values never appear in argv, logs
#   or Puppet facts. VAULT_TOKEN/BVAULT_TOKEN are always forwarded this way.
#   Default: none.
# @param cli_tls_server_name Name the `bvault` wrapper passes as
#   `--tls-server-name`, and the rustion-master-bootstrap wrapper as
#   `VAULT_TLS_SERVER_NAME` (the name the server certificate is verified against;
#   the wrapper connects to https://127.0.0.1). Default (undef): the wrapper
#   picks the name at run time — the lowercased host FQDN (`hostname -f`) when
#   the serving certificate has it as a DNS SAN, otherwise `localhost` when the
#   certificate has that. When the certificate has neither (or the caller
#   cannot read it) the FQDN is used and verification fails with a name
#   mismatch; set this parameter to a SAN the certificate does have. A value
#   set here is used as is and is not checked against the certificate.
#   Operators can override per call with `VAULT_TLS_SERVER_NAME=<name> bvault
#   ...` or `--tls-server-name`.
#   The CLI applies this ONE name to every node that `bvault cluster health`
#   probes (it connects to each peer's address but verifies against this
#   name), so with `cluster_peer_certs` the name must be a SAN on EVERY
#   cluster certificate. `localhost` is on every certificate this module
#   issues since 0.25.0 and is the usual fleet-wide choice.
# @param cluster_peer_certs Hash `fqdn => PEM` with the serving certificate
#   (`server.crt`) of every member of the cluster. When set, the module writes
#   `cluster-peers.pem` and `cluster-ca-bundle.pem` into `$tls_dir` (the bundle
#   is this node's own `server.crt` followed by the peer certificates, so it is
#   a trust anchor for every node, this one included) and the `bvault` wrapper
#   passes the bundle as `--ca-cert` instead of the local `server.crt`.
#   `bvault cluster health` then verifies each peer's self-signed certificate
#   instead of reporting `InvalidCertificate(UnknownIssuer)` / `unreachable`.
#   Only explicit trust anchors are added: verification is never relaxed. Each
#   value must be exactly one PEM `CERTIFICATE` block, otherwise the catalog
#   fails to compile. The bundle is read from the already bind-mounted
#   `$tls_dir` (read-only in the container), so no restart is needed when it
#   changes. Default (undef): the wrapper keeps trusting only the local
#   `server.crt`, as before. Certificates are public; keep the hash in Hiera
#   (not eyaml-encrypted) so changes are reviewable. Reuse one Hiera key for
#   the whole cluster. NOTE: the CLI applies ONE verify name to every node it
#   probes, see `cli_tls_server_name`.
# @param tls_self_signed_reissue When true, the module reissues the
#   self-signed `server.crt`/`server.key` if the certificate on disk lacks any
#   of the expected SAN entries (`tls_self_signed_san`, or the defaults).
#   Default false: an existing certificate is never touched. Only applies to
#   the self-signed certificate (not to one supplied via `tls_cert_*`). A
#   reissue changes the key, so the service container is restarted (brief
#   downtime on that node) and every peer must receive the new certificate in
#   its `cluster_peer_certs` (and any `bastionvault::client` that pins it).
#   See the README, "Reissuing the node certificate", for the order.
# @param hsm_out_dir Host directory bind-mounted into the container at
#   /hsm-out (owner `user`, mode 0750). `bvault operator hsm provision --out
#   /hsm-out/hsm-a.json` writes the attestation bundle (JSON, no secrets)
#   straight to this host directory, so it survives container restarts.
# @param tls_cert_source Optional Puppet `source` URI for the TLS cert file.
# @param tls_cert_content Optional literal PEM content for the TLS cert file.
# @param tls_cert_base64 Optional base64-encoded PEM cert. Decoded on the
#   agent. Convenient when shipping the cert through Hiera/eyaml as a
#   single line. Ignored if `tls_cert_content` or `tls_cert_source` is set.
# @param tls_key_source Optional Puppet `source` URI for the TLS key file.
# @param tls_key_content Optional Sensitive PEM content for the TLS key file.
# @param tls_key_base64 Optional Sensitive base64-encoded PEM key. Decoded on
#   the agent. Ignored if `tls_key_content` or `tls_key_source` is set.
# @param tls_self_signed When true and no cert/key is supplied (and TLS is not
#   disabled), generate a self-signed cert+key on the host the first time the
#   module runs. NOT for production — use a real CA-issued cert in prod.
# @param tls_self_signed_cn CN for the self-signed cert. Defaults to the FQDN.
# @param tls_self_signed_san Array of SAN entries (`DNS:` or `IP:` prefixed)
#   for the self-signed cert, used verbatim. Defaults to DNS:<fqdn>,
#   DNS:<hostname> (both lowercased, from the `networking` facts of the run
#   that generates the cert), DNS:localhost, IP:127.0.0.1, plus the primary
#   IPv4 if known. A cert that already exists is never reissued (the exec is
#   `creates`-guarded), so it keeps the names it was generated with: a cert
#   from a module release before 0.25.0 has no `localhost` / `127.0.0.1`, and
#   one generated while the FQDN did not resolve has no FQDN. To reissue,
#   remove server.crt and server.key and run Puppet — every client that pins
#   the old cert (`bastionvault::client::ca_cert_*`, copies of server.crt)
#   must then receive the new one.
# @param tls_self_signed_days Validity period in days for the self-signed cert.
# @param user            Non-root system user the container runs under.
# @param group           Group for $user.
# @param uid             Optional fixed UID; otherwise allocated by useradd.
# @param gid             Optional fixed GID.
# @param subid_start     First subordinate UID/GID for the rootless namespace.
# @param subid_count     Size of the subordinate UID/GID range (>=65536).
# @param container_uid   UID the bvault process runs as inside the image.
# @param container_gid   GID the bvault process runs as inside the image.
# @param memory_max      systemd MemoryMax for the user slice drop-in.
# @param cpu_quota       systemd CPUQuota for the user slice drop-in.
# @param tasks_max       systemd TasksMax for the user slice drop-in.
# @param io_weight       systemd IOWeight for the user slice drop-in.
# @param log_level       BastionVault log level. A plain level (e.g. 'info') or a
#                        RUST_LOG-style directive list with per-target filters
#                        (e.g. 'info,hiqlite=warn').
# @param log_to_stderr   Mirror operations/security logs to stderr in addition to the on-disk files.
# @param log_rotate_size_mb Per-file rotation threshold in MiB. 0 = use server default (100).
# @param log_rotate_keep    Number of rotated copies kept per stream. 0 = use server default (5).
# @param mode            'single' or 'ha'.
# @param node_id         hiqlite Raft node id (must be in $nodes when ha).
# @param secret_raft     Sensitive shared Raft secret (HA: same on all nodes).
# @param secret_api      Sensitive shared internal-API secret.
# @param raft_listen_addr        HA: bind address for Raft.
# @param raft_port               HA: Raft port.
# @param internal_api_port       HA: hiqlite internal API port.
# @param nodes                   HA: full peer list.
# @param cluster_tls_raft_disable Disable TLS on the Raft channel.
# @param cluster_tls_api_disable  Disable TLS on the hiqlite internal API.
# @param cluster_tls_raft_no_verify Skip peer certificate verification on the
#   Raft channel (`tls_raft_no_verify` in config.hcl). Useful when peers use
#   self-signed certs whose CA isn't yet distributed.
# @param cluster_raft_heartbeat_interval_ms Raft heartbeat interval in ms
#   (`raft_heartbeat_interval_ms` in the storage "hiqlite" block). Also the
#   time-to-live of each AppendEntries call. undef (default) renders nothing and
#   keeps BastionVault's default (500). Needs both election timeouts set too.
# @param cluster_raft_election_timeout_min_ms Minimum Raft election timeout in
#   ms (`raft_election_timeout_min_ms`). undef keeps the default (1500). Must be
#   at least 3 x the heartbeat.
# @param cluster_raft_election_timeout_max_ms Maximum Raft election timeout in
#   ms (`raft_election_timeout_max_ms`, at most 300000). undef keeps the default
#   (3000). Must be greater than the minimum.
# @param cluster_raft_allow_aggressive_timeouts Render
#   `raft_allow_aggressive_timeouts = true`, required by BastionVault for a
#   heartbeat below 500 or an election minimum below 1500. Rendered only when
#   true. All raft timing values must be identical on every node.
# @param cluster_tls_api_no_verify  Skip peer certificate verification on the
#   hiqlite internal API (`tls_api_no_verify` in config.hcl).
# @param cluster_tls_raft_cert    Optional custom cert path inside the container.
#   Set this only when you bring your own mount; if you supply cert *content*
#   via the parameters below the module writes the file for you and points
#   the config at the in-container default path automatically.
# @param cluster_tls_raft_key     Optional custom key path inside the container.
# @param cluster_tls_api_cert     Optional custom cert path inside the container.
# @param cluster_tls_api_key      Optional custom key path inside the container.
# @param cluster_tls_raft_cert_content Optional literal PEM for the Raft cert.
# @param cluster_tls_raft_cert_base64  Optional base64-encoded PEM Raft cert.
# @param cluster_tls_raft_key_content  Optional Sensitive PEM for the Raft key.
# @param cluster_tls_raft_key_base64   Optional Sensitive base64-encoded Raft key.
# @param cluster_tls_api_cert_content  Optional literal PEM for the hiqlite API cert.
# @param cluster_tls_api_cert_base64   Optional base64-encoded PEM hiqlite API cert.
# @param cluster_tls_api_key_content   Optional Sensitive PEM for the hiqlite API key.
# @param cluster_tls_api_key_base64    Optional Sensitive base64-encoded hiqlite API key.
# @param api_addr        Public api_addr URL. Auto-derived if undef.
# @param pid_file        Path used by the binary for its pidfile.
# @param plugin_runtime_dir In-container directory the process-plugin runtime
#   stages plugin executables in before spawning them. The module writes it to
#   both config.hcl (`plugin_runtime_dir`) and the Quadlet unit as the
#   `BV_PLUGIN_RUNTIME_DIR` environment variable; the env var takes precedence
#   and is honoured even before config.hcl is parsed.
#   The OS temp dir (`/tmp`) is frequently mounted `noexec` in hardened
#   containers, which makes `execve` of a process-runtime plugin (e.g.
#   `xca-import`) fail with `EACCES`, surfacing as a generic invoke error;
#   WASM-runtime plugins (e.g. totp) never exec and are unaffected. The default
#   sits under the persistent data bind mount (`/var/lib/bvault/data`), which is
#   writable by the container's non-root uid and exec-allowed; the server
#   creates the subdir on first use. (The image's own `/var/lib/bvault` is a
#   root-owned layer the non-root uid cannot write to, so the runtime dir must
#   live on the data volume.) Set to undef to omit the key and fall back to the
#   server's OS-temp-dir default. On deployments whose data volume is mounted
#   `noexec`, override this with a path backed by a writable, exec-allowed mount.
# @param mcp_enabled When true, renders an `mcp { ... }` block in config.hcl
#   enabling the server's MCP (Model Context Protocol) endpoint. Default false
#   leaves the block out entirely, so the server keeps its built-in default.
# @param mcp_canonical_url Public canonical URL of the MCP endpoint (e.g.
#   `https://bv.example.org:4200/v2/mcp`), written as `canonical_url` inside the
#   `mcp` block. Only rendered when `mcp_enabled` is true; omitted when undef.
# @param mcp_brokered_sessions_enabled When true (and `mcp_enabled` is true),
#   renders `brokered_sessions { enabled = true }` inside the `mcp` block, the
#   server-side switch that lets MCP agents open sessions to resources (e.g.
#   `bv_resource_ssh_exec`). The server also requires the runtime switch
#   `sys/mcp/config.brokered_sessions_enabled` (off by default, set via the
#   API) and a per-binding `connect_allowed` grant; neither is managed here.
# @param mcp_brokered_sessions_protocols Protocols agents may open sessions
#   with, any of `ssh`, `web`, `rdp`. An empty list refuses every protocol.
# @param mcp_brokered_sessions_allowed_target_cidrs Destination allow-list.
#   undef keeps the server default (RFC 1918 + `fc00::/7`); a list replaces
#   that default and an empty list allows no destination.
# @param oidc_enabled When true, declares `bastionvault::oidc`: it installs the
#   operator helper `/srv/scripts/bastionvault/oidc-configure` (and the client
#   secret file, root-only) that enables the OIDC auth method and writes its
#   provider config and roles. Puppet never holds a vault token, so the helper
#   is run once by an operator after `bvault login` (see README "OIDC login").
# @param oidc_mount Mount path of the OIDC auth method (`auth/<oidc_mount>/`).
# @param oidc_discovery_url IdP issuer URL; the server appends
#   `/.well-known/openid-configuration`. Required when `oidc_enabled`.
# @param oidc_client_id OAuth client id registered at the IdP. Required when
#   `oidc_enabled`.
# @param oidc_client_secret OAuth client secret (Sensitive, via eyaml). Written to
#   `${config_dir}/oidc-client-secret` (root:root 0600) and piped to the CLI over
#   stdin so it never appears in a process list. Omit for public/PKCE clients.
# @param oidc_allowed_redirect_uris Redirect-URI whitelist; every entry must also
#   be registered at the IdP.
# @param oidc_scopes Scopes requested at the IdP.
# @param oidc_role_name Name of the single role the module manages (also the
#   provider `default_role`, used when a login names none).
# @param oidc_role_policies Vault policies attached on login.
# @param oidc_role_user_claim ID-token claim naming the principal in audit logs.
# @param oidc_role_groups_claim Optional claim holding the user's group list.
# @param oidc_role_bound_audiences Accepted `aud` values; defaults to the client id.
# @param oidc_role_bound_claims Optional claim => [allowed values] map the ID token
#   must satisfy (e.g. restrict to a group/domain). Sent as JSON.
# @param oidc_role_claim_mappings Optional ID-token claim => token metadata key map.
# @param oidc_role_token_ttl_secs Optional token TTL in seconds (default: server's).
# @param hsm_backend HSM auto-unseal backend. `undef` (default) leaves the
#   server on Shamir unseal (operator enters shares). `mock` uses the software
#   mock HSM (dev/homolog only — no hardware protection; the server refuses it
#   when BVAULT_ENV=production). `yubihsm2` uses a real YubiHSM 2 over a
#   yubihsm-connector. The official container image ships both HSM backends
#   baked in, so no special image is needed; the mock still refuses to run when
#   the environment is production.
# @param hsm_node_id Stable per-node HSM identity written into the seal record
#   and every wrap context. Defaults to the container hostname. In an HA cluster
#   backed by the *mock* it MUST be set to the SAME value on every node (see
#   $hsm_mock_state_content); with real per-node YubiHSMs each node uses its own.
# @param hsm_recovery Recovery posture recorded at init: `none` (losing every
#   cluster HSM makes the vault unrecoverable — the intended auto-unseal
#   posture) or `shamir-ceremony` (an offline recovery-share set is produced).
# @param hsm_pqc_key_cache_ttl Optional cache TTL for PQC custody keys, e.g.
#   `'60s'` / `'500ms'` / `'0'` to disable. Omitted ⇒ server default (60s).
# @param hsm_domains Optional YubiHSM domain list the objects live in. Omitted
#   ⇒ `[1]`. Mock ignores it.
# @param hsm_auth_key_id Optional override for the auth key object id (default 1).
# @param hsm_wrap_barrier_key_id Optional override for the barrier-KEK wrap key
#   object id (default 2).
# @param hsm_wrap_pqc_key_id Optional override for the PQC wrap key id (default 3).
# @param hsm_identity_key_id Optional override for the identity key id (default 4).
# @param hsm_authz_key_id Optional override for the authz key id (default 5).
# @param hsm_mock_state_path In-container path where the mock persists its
#   object store. Must live under the data volume (`/var/lib/bvault/data`) so it
#   survives restarts; when $hsm_mock_state_content is supplied the module writes
#   the file to the host path that maps here.
# @param hsm_mock_state_content Literal JSON of a provisioned mock device
#   (serial + wrap/identity/authz keys). Supply this to PIN device material —
#   required to run the mock on an HA cluster, where every node must load
#   byte-identical material (and share $hsm_node_id) so peers can unwrap the
#   replicated KEK. Provision once (`bvault server` + `bvault operator init` on
#   one node), copy the resulting mock-hsm.json here, distribute to all nodes.
#   Sensitive — never rendered in diffs. Omit for a single node to let the mock
#   self-provision on first boot.
# @param hsm_mock_state_base64 Base64-encoded form of $hsm_mock_state_content
#   (convenient via Hiera/eyaml). Ignored if $hsm_mock_state_content is set.
# @param hsm_gateway_config_content Literal HCL of `hsm-gateway.hcl`. REQUIRED
#   (this or $hsm_gateway_config_source) when $hsm_backend is `yubihsm2` (not needed for `mock`). Written to
#   `${config_dir}/hsm-gateway/hsm-gateway.hcl` on the host; that directory is
#   bind-mounted read-only at /etc/bvault/hsm-gateway/, so the container sees
#   /etc/bvault/hsm-gateway/hsm-gateway.hcl and always the current content. Edit it
#   on the host (Hiera), not in the container. Paths inside it are CONTAINER paths
#   (e.g. `/hsm-out/hsm-a.pem`).
# @param hsm_gateway_config_source Puppet `source` for `hsm-gateway.hcl`; used when
#   $hsm_gateway_config_content is unset.
# @param hsm_topology `per-node` (default; one device per node, `connector` +
#   `password`) or `pool` (BastionVault HSM pool: up to two devices shared by the
#   whole cluster; `yubihsm2` only). Pool nodes use per-node credentials kept in
#   $hsm_credential_dir instead of a password, so $hsm_connector, $hsm_password and
#   the object-id overrides are not used (the server refuses them in a pool).
#   Setup order: `provision` each device, `bootstrap` (attests both members and
#   enrols the node), then `init` — see README. NOTE: upstream has not yet run the
#   hardware validation (T454 phase 7) of the YubiHSM 2 pool path.
# @param hsm_members Pool members, name => `{ serial, connector | gateway }`.
#   One or two. The device on this host uses `connector` (e.g.
#   `http://127.0.0.1:12345`); a device on another host uses `gateway`
#   (`https://<host>:8250`, the peer's `bvault hsm-gateway`) and needs $hsm_link.
#   The member name is the name given to `bootstrap --bundle <name>=…`; `serial`
#   is the device serial from its attestation bundle.
# @param hsm_link This node's mTLS identity for the gateways, `{ ca_file,
#   cert_file, key_file }` as CONTAINER paths (files installed through
#   $hsm_link_files appear under /hsm-out). Required when any member has a
#   `gateway`. `cert_file` needs a DNS SAN equal to $hsm_node_id.
# @param hsm_credential_dir Container path where the pool keeps this node's
#   per-device credentials. Must live under /var/lib/bvault/data/ (the data
#   volume); the module creates the host directory 0700.
# @param hsm_attestation_roots_file Container path of the PEM trust file with the
#   Yubico attestation root and intermediates (you supply it; the module never
#   downloads it). Without it every YubiHSM 2 attestation is refused. Install it
#   via $hsm_link_files (then it is /hsm-out/<name>).
# @param hsm_min_wrap_copies Pool only: copies a new key needs before it is
#   stored, 1 (default) or 2. 2 is refused with a single member.
# @param hsm_gateway_enable When true (default) and $hsm_backend is `yubihsm2`, the
#   module runs `bvault hsm-gateway` as its own rootless Quadlet service
#   (`bastionvault-hsm-gateway.service`, `Restart=always`, started at boot through
#   the user's linger) from the same image, with $hsm_gateway_config_dir and
#   $hsm_out_dir mounted read-only. It is restarted when hsm-gateway.hcl, its
#   certificate files (hsm_link_files) or the unit change. The listen port comes
#   from your `hsm-gateway.hcl` (normally 8250): open it between the nodes.
# @param hsm_link_files TLS material for the HSM link (CA, gateway and node
#   certificates/keys) generated OFF the servers with `tools/bvault-hsm-pki` and
#   installed verbatim into `hsm_out_dir`, so every node gets byte-identical
#   files from one CA. Keyed by file name (`ca.pem`, `hsm-a.pem`, `hsm-a.key`,
#   ...); each value takes exactly one of `content`, `base64` or `source`.
#   Names ending in `.key` are written 0600, everything else 0644; owner is
#   `user`. Never put `ca.key` here — it must stay offline (rejected).
# @param hsm_connector YubiHSM connector URL (e.g. `http://127.0.0.1:12345`).
#   REQUIRED for `yubihsm2`. Under host networking a connector on the host's
#   loopback is reachable from the container as-is.
# @param hsm_password YubiHSM authentication password for $hsm_auth_key_id.
#   REQUIRED for `yubihsm2`. Sensitive — injected into the container via an
#   EnvironmentFile and referenced from config.hcl as `env:BASTIONVAULT_HSM_PASSWORD`,
#   never written into config.hcl in the clear.
# @param manage_selinux  Manage SELinux fcontext entries for module-owned paths.
# @param manage_firewall Open $listen_port in firewalld (off by default).
# @param mount_host_ca_bundle When true, bind-mount the host's system CA trust
#   bundle read-only into the container so bvault trusts the same CAs as the
#   host (corporate root CAs added via `update-ca-trust`, etc.).
# @param host_ca_bundle_path Override for the host CA bundle path. When undef
#   (default), the module auto-detects the canonical EL location
#   (`/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem`).
# @param extra_ca_certs Hash of additional CA certificates to install into the
#   host trust store (`/etc/pki/ca-trust/source/anchors/bvault-<name>.crt`).
#   `update-ca-trust extract` is run to rebuild the bundle, and the service is
#   restarted so the container picks up the new anchors. Each entry accepts
#   one of `content` (literal PEM), `base64` (base64-encoded PEM), or
#   `source` (Puppet file source URI). Useful when bvault TLS material is
#   signed by an internal CA that isn't in the system trust store yet —
#   without this, peer Raft / hiqlite API verification fails.
#
# @example
#   include bastionvault
class bastionvault (
  String[1]                                    $registry        = 'docker.io',
  String                                       $image_account   = '',
  String[1]                                    $image_name      = 'bastionvault',
  String[1]                                    $image_tag       = '0.3.2',
  Optional[String[1]]                          $registry_username = undef,
  Optional[Variant[Sensitive[String[1]], String[1]]] $registry_password = undef,

  Stdlib::Port                                 $listen_port     = 4200,
  Stdlib::Port                                 $container_port  = 8200,
  Stdlib::IP::Address                          $listen_address  = '0.0.0.0',
  Boolean                                      $tls_disable     = false,
  Enum['host', 'pasta', 'slirp4netns']         $network_mode    = 'host',

  Stdlib::Absolutepath                         $data_dir        = '/srv/application-data/bastionvault',
  Stdlib::Absolutepath                         $config_dir      = '/srv/application-config/bastionvault',
  Stdlib::Absolutepath                         $tls_dir         = '/srv/application-config/bastionvault/tls',
  Stdlib::Absolutepath                         $log_dir         = '/srv/application-logs/bastionvault',
  Stdlib::Absolutepath                         $backup_dir      = '/srv/application-data/bastionvault/backups',

  Optional[String]                             $tls_cert_source  = undef,
  Optional[String]                             $tls_cert_content = undef,
  Optional[String]                             $tls_cert_base64  = undef,
  Optional[String]                             $tls_key_source   = undef,
  Optional[Sensitive[String]]                  $tls_key_content  = undef,
  Optional[Variant[Sensitive[String], String]] $tls_key_base64   = undef,

  Boolean                                      $tls_self_signed      = true,
  Optional[String[1]]                          $tls_self_signed_cn   = undef,
  Optional[Array[String[1]]]                   $tls_self_signed_san  = undef,
  Integer[1]                                   $tls_self_signed_days = 825,

  # Host-side path where puppet publishes a world-readable copy of the
  # serving cert. Useful only for bare-metal `bvault` CLI installs that
  # read directly from the host filesystem. The default rootless-podman
  # deployment runs the CLI inside the container via `podman exec` (see
  # bastionvault::cli), so the host copy is invisible there and the
  # wrapper instead loads /etc/bvault/tls/server.crt — the bind-mounted
  # serving cert. Defaults to undef (no publication); set to a path to
  # opt in.
  Optional[Stdlib::Absolutepath]               $cli_trust_path       = undef,

  # Host-side directory for the bvault CLI's on-disk token helper. The
  # wrapper bind-mounts this into the container at /etc/bvault/cli-tokens
  # and sets $BVAULT_TOKEN_FILE per invoking host user, so the token
  # issued by `bvault login` survives across container restarts and
  # across podman exec invocations. The directory is created owned by
  # the container UID/GID so the in-container CLI can write to it.
  Stdlib::Absolutepath                         $cli_token_dir       = '/srv/application-config/bastionvault/cli-tokens',

  Stdlib::Absolutepath                         $hsm_out_dir         = '/var/lib/bastionvault/hsm-out',
  Array[Pattern[/\A[A-Za-z_][A-Za-z0-9_]*\z/]]  $cli_passthrough_env = [],
  Optional[String[1]]                          $cli_tls_server_name = undef,
  Optional[Hash[String[1], String[1]]]         $cluster_peer_certs = undef,
  Boolean                                      $tls_self_signed_reissue = false,

  String[1]                                    $user            = 'bastionvault',
  String[1]                                    $group           = 'bastionvault',
  Optional[Integer]                            $uid             = undef,
  Optional[Integer]                            $gid             = undef,

  Integer[1000]                                $subid_start     = 1000000,
  Integer[65536]                               $subid_count     = 65536,

  Integer[0]                                   $container_uid   = 65532,
  Integer[0]                                   $container_gid   = 65532,

  String[1]                                    $memory_max      = '2G',
  String[1]                                    $cpu_quota       = '200%',
  Integer                                      $tasks_max       = 4096,
  Integer                                      $io_weight       = 100,

  Pattern[/\A([A-Za-z0-9_:.*-]+=)?(trace|debug|info|warn|error|off)(,([A-Za-z0-9_:.*-]+=)?(trace|debug|info|warn|error|off))*\z/] $log_level = 'info',
  Boolean                                      $log_to_stderr      = true,
  Integer[0]                                   $log_rotate_size_mb = 0,
  Integer[0]                                   $log_rotate_keep    = 0,

  Enum['single','ha']                          $mode            = 'single',
  Integer[1, 255]                              $node_id         = 1,
  Variant[Sensitive[String[1]], String[1]]     $secret_raft     = Sensitive('CHANGE_ME_RAFT'),
  Variant[Sensitive[String[1]], String[1]]     $secret_api      = Sensitive('CHANGE_ME_API_'),

  Stdlib::Host                                 $raft_listen_addr  = '0.0.0.0',
  Stdlib::Port                                 $raft_port         = 8210,
  Stdlib::Port                                 $internal_api_port = 8220,
  Optional[Array[Struct[{
        id        => Integer[1, 255],
        raft_host => Stdlib::Host,
        raft_port => Stdlib::Port,
        api_host  => Stdlib::Host,
        api_port  => Stdlib::Port,
  }]]]                                          $nodes           = undef,

  Boolean                                      $cluster_tls_raft_disable   = false,
  Boolean                                      $cluster_tls_api_disable    = false,
  Boolean                                      $cluster_tls_raft_no_verify = false,
  Boolean                                      $cluster_tls_api_no_verify  = false,
  Optional[Integer[100, 60000]]                $cluster_raft_heartbeat_interval_ms   = undef,
  Optional[Integer[1]]                         $cluster_raft_election_timeout_min_ms = undef,
  Optional[Integer[1, 300000]]                 $cluster_raft_election_timeout_max_ms = undef,
  Boolean                                      $cluster_raft_allow_aggressive_timeouts = false,
  Optional[Stdlib::Absolutepath]               $cluster_tls_raft_cert    = undef,
  Optional[Stdlib::Absolutepath]               $cluster_tls_raft_key     = undef,
  Optional[Stdlib::Absolutepath]               $cluster_tls_api_cert     = undef,
  Optional[Stdlib::Absolutepath]               $cluster_tls_api_key      = undef,

  Optional[String]                             $cluster_tls_raft_cert_content = undef,
  Optional[String]                             $cluster_tls_raft_cert_base64  = undef,
  Optional[Sensitive[String]]                  $cluster_tls_raft_key_content  = undef,
  Optional[Variant[Sensitive[String], String]] $cluster_tls_raft_key_base64   = undef,

  Optional[String]                             $cluster_tls_api_cert_content  = undef,
  Optional[String]                             $cluster_tls_api_cert_base64   = undef,
  Optional[Sensitive[String]]                  $cluster_tls_api_key_content   = undef,
  Optional[Variant[Sensitive[String], String]] $cluster_tls_api_key_base64    = undef,

  Optional[Stdlib::HTTPSUrl]                   $api_addr        = undef,
  Stdlib::Absolutepath                         $pid_file        = '/var/run/bvault.pid',

  Optional[Stdlib::Absolutepath]               $plugin_runtime_dir = '/var/lib/bvault/data/plugin-run',

  Boolean                                      $mcp_enabled        = false,
  Optional[Stdlib::HTTPSUrl]                   $mcp_canonical_url  = undef,

  Boolean                                      $mcp_brokered_sessions_enabled              = false,
  Array[Enum['ssh', 'web', 'rdp']]             $mcp_brokered_sessions_protocols            = ['ssh'],
  Optional[Array[String[1]]]                   $mcp_brokered_sessions_allowed_target_cidrs = undef,

  Boolean                                      $oidc_enabled       = false,
  String[1]                                    $oidc_mount         = 'oidc',
  Optional[Stdlib::HTTPSUrl]                   $oidc_discovery_url = undef,
  Optional[String[1]]                          $oidc_client_id     = undef,
  Optional[Variant[Sensitive[String[1]], String[1]]] $oidc_client_secret = undef,
  Array[String[1]]                             $oidc_allowed_redirect_uris = [],
  Array[String[1]]                             $oidc_scopes        = ['openid', 'profile', 'email'],
  String[1]                                    $oidc_role_name     = 'default',
  Array[String[1]]                             $oidc_role_policies = ['default'],
  String[1]                                    $oidc_role_user_claim = 'email',
  Optional[String[1]]                          $oidc_role_groups_claim = undef,
  Optional[Array[String[1]]]                   $oidc_role_bound_audiences = undef,
  Hash[String[1], Array[String[1]]]            $oidc_role_bound_claims = {},
  Hash[String[1], String[1]]                   $oidc_role_claim_mappings = {},
  Optional[Integer[0]]                         $oidc_role_token_ttl_secs = undef,

  # ── HSM auto-unseal (BastionVault v0.24.0+; both backends baked into the stock image) ──
  Optional[Enum['mock', 'yubihsm2']]           $hsm_backend             = undef,
  Optional[String[1]]                          $hsm_node_id             = undef,
  Enum['none', 'shamir-ceremony']              $hsm_recovery            = 'none',
  Optional[String[1]]                          $hsm_pqc_key_cache_ttl   = undef,
  Optional[Array[Integer[0, 65535]]]           $hsm_domains             = undef,
  Optional[Integer[0, 65535]]                  $hsm_auth_key_id         = undef,
  Optional[Integer[0, 65535]]                  $hsm_wrap_barrier_key_id = undef,
  Optional[Integer[0, 65535]]                  $hsm_wrap_pqc_key_id     = undef,
  Optional[Integer[0, 65535]]                  $hsm_identity_key_id     = undef,
  Optional[Integer[0, 65535]]                  $hsm_authz_key_id        = undef,

  # mock backend
  Stdlib::Absolutepath                         $hsm_mock_state_path     = '/var/lib/bvault/data/mock-hsm.json',
  Optional[Variant[Sensitive[String], String]] $hsm_mock_state_content  = undef,
  Optional[Variant[Sensitive[String], String]] $hsm_mock_state_base64   = undef,

  # yubihsm2 backend
  Optional[String[1]]                          $hsm_connector           = undef,
  Optional[Variant[Sensitive[String[1]], String[1]]] $hsm_password      = undef,

  # HSM pool topology (yubihsm2)
  Enum['per-node', 'pool']                     $hsm_topology               = 'per-node',
  Hash[Pattern[/\A[A-Za-z0-9._-]{1,64}\z/], Struct[{
        'serial'               => String[1],
        Optional['connector']  => String[1],
        Optional['gateway']    => String[1],
  }]]                                          $hsm_members                = {},
  Optional[Struct[{
        'ca_file'   => Stdlib::Absolutepath,
        'cert_file' => Stdlib::Absolutepath,
        'key_file'  => Stdlib::Absolutepath,
  }]]                                          $hsm_link                   = undef,
  Stdlib::Absolutepath                         $hsm_credential_dir         = '/var/lib/bvault/data/hsm-credentials',
  Optional[Stdlib::Absolutepath]               $hsm_attestation_roots_file = undef,
  Optional[Integer[1, 2]]                      $hsm_min_wrap_copies        = undef,

  # HSM gateway as a managed service (yubihsm2)
  Boolean                                      $hsm_gateway_enable         = true,

  # HSM link TLS files (from tools/bvault-hsm-pki), installed into $hsm_out_dir
  Hash[Pattern[/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/], Struct[{
        Optional['content'] => String[1],
        Optional['base64']  => String[1],
        Optional['source']  => String[1],
  }]]                                          $hsm_link_files             = {},

  # hsm-gateway config (required when $hsm_backend is yubihsm2)
  Optional[String[1]]                          $hsm_gateway_config_content = undef,
  Optional[String[1]]                          $hsm_gateway_config_source  = undef,

  Boolean                                      $manage_selinux  = true,
  Boolean                                      $manage_firewall = false,

  Boolean                                      $mount_host_ca_bundle = true,
  Optional[Stdlib::Absolutepath]               $host_ca_bundle_path  = undef,

  Hash[String[1], Struct[{
        Optional['content'] => String,
        Optional['base64']  => String,
        Optional['source']  => String,
  }]]                                          $extra_ca_certs       = {},
) {
  # OS gate.
  if $facts['os']['family'] != 'RedHat' {
    fail("bastionvault supports RedHat-family OS only (got ${facts['os']['family']}).")
  }
  $_majver = $facts['os']['release']['major']
  unless $_majver in ['9', '10'] {
    fail("bastionvault supports EL9 and EL10 only (got major=${_majver}).")
  }

  # image_account hygiene: no leading/trailing slashes.
  if $image_account != '' and $image_account =~ /\A\/|\/\z/ {
    fail("image_account must not start or end with '/': '${image_account}'")
  }

  # Registry credentials are all-or-nothing.
  $_reg_user_set = $registry_username != undef
  $_reg_pw_set   = $registry_password != undef
  if $_reg_user_set != $_reg_pw_set {
    fail('bastionvault: registry_username and registry_password must be set together.')
  }

  # Composed image reference.
  $image_ref = $image_account ? {
    ''      => "${registry}/${image_name}:${image_tag}",
    default => "${registry}/${image_account}/${image_name}:${image_tag}",
  }

  # HA validation.
  #
  # The checks below guard against the hiqlite malformed-bind bug where
  # "<listen_addr>:<port>" gets re-concatenated with the configured port on
  # restart (e.g. "host:8210:8220"). Drift between cluster-wide
  # port_api/port_raft and per-node entries is silently catastrophic.
  #
  # raft_listen_addr is the local *bind* address and is independent of the
  # membership host published in $nodes[*].raft_host/api_host. 0.0.0.0 is
  # permitted (and often required under rootless/pasta networking where the
  # FQDN does not resolve to a bindable interface inside the container);
  # only the per-node membership hosts must be routable.
  if $mode == 'ha' {
    if $nodes == undef or empty($nodes) {
      fail('bastionvault: $mode is "ha" but $nodes is empty.')
    }
    $_node_ids = $nodes.map |$n| { $n['id'] }
    unless $node_id in $_node_ids {
      fail("bastionvault: \$node_id=${node_id} not present in \$nodes ids ${_node_ids}.")
    }

    # Every node entry must agree with the cluster-wide port assignment.
    # hiqlite assumes a uniform port plan; mismatched values produce the
    # "0.0.0.0:8220:8210" malformed-bind bug on restart.
    $nodes.each |$n| {
      if $n['raft_port'] != $raft_port {
        fail("bastionvault: nodes[id=${n['id']}].raft_port=${n['raft_port']} does not match cluster \$raft_port=${raft_port}. All nodes must use the same Raft port.")
      }
      if $n['api_port'] != $internal_api_port {
        fail("bastionvault: nodes[id=${n['id']}].api_port=${n['api_port']} does not match cluster \$internal_api_port=${internal_api_port}. All nodes must use the same hiqlite API port.")
      }
      if $n['raft_host'] in ['0.0.0.0', '::', '', undef] {
        fail("bastionvault: nodes[id=${n['id']}].raft_host is not a routable host. Use the peer's FQDN.")
      }
      if $n['api_host'] in ['0.0.0.0', '::', '', undef] {
        fail("bastionvault: nodes[id=${n['id']}].api_host is not a routable host. Use the peer's FQDN.")
      }
    }
  }

  # ── Raft timing validation ───────────────────────────────────────────
  # Same rules BastionVault enforces at startup, caught here so a bad value
  # fails the catalog instead of crash-looping the node. Nothing runs when none
  # of the three values is set.
  # cluster_peer_certs: every value must be exactly one PEM CERTIFICATE block
  # (a DER certificate always starts "MI"; the base64 body has no dashes, so a
  # second block or a private key cannot hide in the same value). A bad entry
  # fails the catalog instead of landing in a trust bundle.
  if $cluster_peer_certs != undef {
    $cluster_peer_certs.each |$_peer, $_pem| {
      unless $_pem =~ /\A\s*-----BEGIN CERTIFICATE-----\s+MI[A-Za-z0-9+\/=\s]+-----END CERTIFICATE-----\s*\z/ {
        fail("bastionvault: cluster_peer_certs['${_peer}'] is not a single PEM CERTIFICATE block (no private keys, no chains, no other content).")
      }
    }
  }

  $_hb  = $cluster_raft_heartbeat_interval_ms
  $_emin = $cluster_raft_election_timeout_min_ms
  $_emax = $cluster_raft_election_timeout_max_ms

  if $_hb != undef and ($_emin == undef or $_emax == undef) {
    fail('bastionvault: $cluster_raft_heartbeat_interval_ms requires $cluster_raft_election_timeout_min_ms and $cluster_raft_election_timeout_max_ms to be set with it (the election minimum must be at least 3 x the heartbeat).')
  }
  if $_hb != undef and $_emin != undef and $_emin < ($_hb * 3) {
    fail("bastionvault: cluster_raft_election_timeout_min_ms=${cluster_raft_election_timeout_min_ms} must be at least 3 x cluster_raft_heartbeat_interval_ms=${cluster_raft_heartbeat_interval_ms}.")
  }
  if $_emin != undef and $_emax != undef and $_emax <= $_emin {
    fail("bastionvault: cluster_raft_election_timeout_max_ms=${cluster_raft_election_timeout_max_ms} must be greater than cluster_raft_election_timeout_min_ms=${cluster_raft_election_timeout_min_ms}.")
  }
  if !$cluster_raft_allow_aggressive_timeouts {
    if ($_hb != undef and $_hb < 500) or ($_emin != undef and $_emin < 1500) {
      fail('bastionvault: $cluster_raft_heartbeat_interval_ms below 500 or $cluster_raft_election_timeout_min_ms below 1500 requires $cluster_raft_allow_aggressive_timeouts = true.')
    }
  }

  # ── HSM validation ─────────────────────────────────────────────────────
  # Fixed env var name the container reads the YubiHSM password from; config.hcl
  # references it as `env:...` and bastionvault::config writes it to hsm.env.
  $hsm_password_env = 'BASTIONVAULT_HSM_PASSWORD'

  if $hsm_backend == 'yubihsm2' and $hsm_topology == 'per-node' {
    if $hsm_connector == undef {
      fail('bastionvault: $hsm_backend is "yubihsm2" but $hsm_connector is unset (e.g. "http://127.0.0.1:12345").')
    }
    if $hsm_password == undef {
      fail('bastionvault: $hsm_backend is "yubihsm2" but $hsm_password is unset.')
    }
  }

  # Pool topology: yubihsm2 only, 1-2 members, each reached by exactly one of
  # connector/gateway, and a link identity whenever a gateway is used.
  if $hsm_topology == 'per-node' and !empty($hsm_members) {
    fail('bastionvault: $hsm_members is only valid with $hsm_topology = "pool".')
  }
  if $hsm_topology == 'pool' {
    if $hsm_backend != 'yubihsm2' {
      fail('bastionvault: $hsm_topology = "pool" requires $hsm_backend = "yubihsm2".')
    }
    if $hsm_node_id == undef {
      fail('bastionvault: $hsm_topology = "pool" requires $hsm_node_id (the link certificate SAN must equal it).')
    }
    $_n_members = length($hsm_members)
    if $_n_members < 1 or $_n_members > 2 {
      fail("bastionvault: a pool needs one or two \$hsm_members (got ${_n_members}).")
    }
    if $hsm_min_wrap_copies == 2 and $_n_members < 2 {
      fail('bastionvault: $hsm_min_wrap_copies = 2 is refused with a single pool member.')
    }
    if $hsm_credential_dir !~ /\A\/var\/lib\/bvault\/data\// {
      fail("bastionvault: \$hsm_credential_dir must be under /var/lib/bvault/data/ (the data volume); got '${hsm_credential_dir}'.")
    }
    $hsm_members.each |$_m, $_spec| {
      $_has_conn = $_spec['connector'] != undef
      $_has_gw   = $_spec['gateway'] != undef
      if $_has_conn == $_has_gw {
        fail("bastionvault: \$hsm_members['${_m}'] needs exactly one of connector or gateway.")
      }
      if $_spec['gateway'] != undef and $_spec['gateway'] !~ /\Ahttps:\/\// {
        fail("bastionvault: \$hsm_members['${_m}'].gateway must be an https:// URL.")
      }
    }
    $_gateway_members = $hsm_members.filter |$_m, $_spec| { $_spec['gateway'] != undef }
    if !empty($_gateway_members) and $hsm_link == undef {
      fail('bastionvault: a pool member uses a gateway, so $hsm_link { ca_file, cert_file, key_file } is required.')
    }
  }

  # hsm-gateway.hcl must exist (and is mounted into the container) whenever the
  # yubihsm2 HSM backend is in use (the mock needs no gateway).
  # A dedicated DIRECTORY is bind-mounted (not the single file): Puppet rewrites
  # files by rename, and a single-file bind mount keeps pointing at the replaced
  # inode, so the container would keep reading a stale hsm-gateway.hcl.
  $hsm_gateway_config_dir = "${config_dir}/hsm-gateway"
  $hsm_gateway_config     = "${hsm_gateway_config_dir}/hsm-gateway.hcl"
  $hsm_gateway_service    = $hsm_backend ? {
    'yubihsm2' => $hsm_gateway_enable,
    default    => false,
  }
  if $hsm_backend == 'yubihsm2' and $hsm_gateway_config_content == undef and $hsm_gateway_config_source == undef {
    fail("bastionvault: \$hsm_backend is \"${hsm_backend}\" but neither \$hsm_gateway_config_content nor \$hsm_gateway_config_source is set — hsm-gateway.hcl is required for the yubihsm2 backend.")
  }

  # HSM link files: exactly one source per file, and the offline CA key must
  # never be shipped to a server.
  $hsm_link_files.each |$_f, $_spec| {
    if $_f == 'ca.key' {
      fail('bastionvault: $hsm_link_files must not contain ca.key — the CA private key stays offline.')
    }
    $_n = ($_spec['content'] ? { undef => 0, default => 1 }) + ($_spec['base64'] ? { undef => 0, default => 1 }) + ($_spec['source'] ? { undef => 0, default => 1 })
    if $_n != 1 {
      fail("bastionvault: \$hsm_link_files['${_f}'] needs exactly one of content, base64 or source.")
    }
  }

  if $hsm_backend == 'mock' {
    # The mock gives NO hardware protection and every node in a cluster must
    # present byte-identical device material (same wrap-barrier + bv-authz
    # keys) under a shared node_id, because the wrapped KEK blob is bound to
    # both the wrapping device's authz-key fingerprint and the node_id. Enforce
    # that operators pin the material and the id when running mock in HA.
    if $mode == 'ha' {
      if $hsm_node_id == undef {
        fail('bastionvault: mock HSM in HA requires $hsm_node_id — set the SAME value on every node (the seal record is keyed by it and it is bound into every wrap context).')
      }
      if $hsm_mock_state_content == undef and $hsm_mock_state_base64 == undef {
        fail('bastionvault: mock HSM in HA requires $hsm_mock_state_content/$hsm_mock_state_base64 — every node must load byte-identical mock device material so peers can unwrap the replicated KEK. Provision once (`bvault server` + `bvault operator init` on one node), then distribute that mock-hsm.json to all nodes.')
      }
    }
    # When pinning material, we place the file on the host path that maps into
    # the container's data volume; require the in-container path to live there.
    if ($hsm_mock_state_content != undef or $hsm_mock_state_base64 != undef)
    and $hsm_mock_state_path !~ /\A\/var\/lib\/bvault\/data\// {
      fail("bastionvault: \$hsm_mock_state_path must be under /var/lib/bvault/data/ when supplying \$hsm_mock_state_content (so the file lands in the mounted data volume); got '${hsm_mock_state_path}'.")
    }
  }

  # Normalize secrets to Sensitive. Operators may pass either a Sensitive
  # value (preferred — eyaml decrypts to Sensitive automatically) or a plain
  # String. Downstream code and templates always read the *_sensitive vars.
  $secret_raft_sensitive = $secret_raft ? {
    Sensitive => $secret_raft,
    default   => Sensitive($secret_raft),
  }
  $secret_api_sensitive = $secret_api ? {
    Sensitive => $secret_api,
    default   => Sensitive($secret_api),
  }

  # Placeholder secret warning (compile-time, no Sensitive leak).
  if $secret_raft_sensitive.unwrap == 'CHANGE_ME_RAFT' or $secret_api_sensitive.unwrap == 'CHANGE_ME_API_' {
    warning('bastionvault: Raft/API secrets are still set to placeholder values. Set them via Hiera eyaml before production use.')
  }

  # ---------------------------------------------------------------------------
  # TLS material resolution.
  #
  # For each (cert, key) pair the operator can supply input in any of these
  # forms (highest precedence first):
  #   1. *_content  — literal PEM string
  #   2. *_base64   — base64-encoded PEM (decoded on the agent)
  #   3. *_source   — Puppet file `source` URI            (listener only)
  # The resolved `*_pem_effective` variables below are consumed by
  # `bastionvault::config` to materialise the files; `*_path_effective` is the
  # in-container path written into config.hcl.
  # ---------------------------------------------------------------------------

  # Listener cert/key.
  $tls_cert_pem_effective = $tls_cert_content ? {
    undef   => $tls_cert_base64 ? {
      undef   => undef,
      default => base64('decode', $tls_cert_base64),
    },
    default => $tls_cert_content,
  }
  $_tls_key_b64_unwrapped = $tls_key_base64 ? {
    undef     => undef,
    Sensitive => $tls_key_base64.unwrap,
    default   => $tls_key_base64,
  }
  $tls_key_pem_effective = $tls_key_content ? {
    undef   => $_tls_key_b64_unwrapped ? {
      undef   => undef,
      default => Sensitive(base64('decode', $_tls_key_b64_unwrapped)),
    },
    default => $tls_key_content,
  }

  # Cluster Raft cert/key.
  $cluster_tls_raft_cert_pem_effective = $cluster_tls_raft_cert_content ? {
    undef   => $cluster_tls_raft_cert_base64 ? {
      undef   => undef,
      default => base64('decode', $cluster_tls_raft_cert_base64),
    },
    default => $cluster_tls_raft_cert_content,
  }
  $_raft_key_b64_unwrapped = $cluster_tls_raft_key_base64 ? {
    undef     => undef,
    Sensitive => $cluster_tls_raft_key_base64.unwrap,
    default   => $cluster_tls_raft_key_base64,
  }
  $cluster_tls_raft_key_pem_effective = $cluster_tls_raft_key_content ? {
    undef   => $_raft_key_b64_unwrapped ? {
      undef   => undef,
      default => Sensitive(base64('decode', $_raft_key_b64_unwrapped)),
    },
    default => $cluster_tls_raft_key_content,
  }

  # Cluster hiqlite API cert/key.
  $cluster_tls_api_cert_pem_effective = $cluster_tls_api_cert_content ? {
    undef   => $cluster_tls_api_cert_base64 ? {
      undef   => undef,
      default => base64('decode', $cluster_tls_api_cert_base64),
    },
    default => $cluster_tls_api_cert_content,
  }
  $_api_key_b64_unwrapped = $cluster_tls_api_key_base64 ? {
    undef     => undef,
    Sensitive => $cluster_tls_api_key_base64.unwrap,
    default   => $cluster_tls_api_key_base64,
  }
  $cluster_tls_api_key_pem_effective = $cluster_tls_api_key_content ? {
    undef   => $_api_key_b64_unwrapped ? {
      undef   => undef,
      default => Sensitive(base64('decode', $_api_key_b64_unwrapped)),
    },
    default => $cluster_tls_api_key_content,
  }

  # In-container paths to write into config.hcl. Operator-supplied container
  # path wins; otherwise, if we have content, point at the file we will write
  # into $tls_dir (mounted at /etc/bvault/tls inside the container).
  $cluster_tls_raft_cert_path_effective = $cluster_tls_raft_cert ? {
    undef   => $cluster_tls_raft_cert_pem_effective ? {
      undef   => undef,
      default => '/etc/bvault/tls/raft.crt',
    },
    default => $cluster_tls_raft_cert,
  }
  $cluster_tls_raft_key_path_effective = $cluster_tls_raft_key ? {
    undef   => $cluster_tls_raft_key_pem_effective ? {
      undef   => undef,
      default => '/etc/bvault/tls/raft.key',
    },
    default => $cluster_tls_raft_key,
  }
  $cluster_tls_api_cert_path_effective = $cluster_tls_api_cert ? {
    undef   => $cluster_tls_api_cert_pem_effective ? {
      undef   => undef,
      default => '/etc/bvault/tls/cluster-api.crt',
    },
    default => $cluster_tls_api_cert,
  }
  $cluster_tls_api_key_path_effective = $cluster_tls_api_key ? {
    undef   => $cluster_tls_api_key_pem_effective ? {
      undef   => undef,
      default => '/etc/bvault/tls/cluster-api.key',
    },
    default => $cluster_tls_api_key,
  }

  # Effective host CA bundle path. RHEL-family canonical location is the
  # `update-ca-trust`-managed extracted bundle, which always exists when the
  # `ca-certificates` package is installed (it is in the EL base).
  $host_ca_bundle_effective = $host_ca_bundle_path ? {
    undef   => '/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem',
    default => $host_ca_bundle_path,
  }

  # Port the in-container listener actually binds. Under host networking there
  # is no port translation, so the listener binds the canonical host-facing
  # $listen_port directly; under the user-mode stacks (pasta/slirp4netns) the
  # listener stays on $container_port and Quadlet maps $listen_port:$container_port.
  # config.hcl and the CLI wrapper both consume $service_port, so the external
  # contract ($listen_port and $api_addr) is identical across modes.
  $service_port = $network_mode ? {
    'host'  => $listen_port,
    default => $container_port,
  }

  # Effective api_addr if operator did not pin one.
  $api_addr_effective = $api_addr ? {
    undef   => "https://${facts['networking']['fqdn']}:${listen_port}",
    default => $api_addr,
  }

  # ── HSM effective values ───────────────────────────────────────────────
  # YubiHSM password → Sensitive (for the hsm.env EnvironmentFile).
  $hsm_password_sensitive = $hsm_password ? {
    undef     => undef,
    Sensitive => $hsm_password,
    default   => Sensitive($hsm_password),
  }

  # Mock device material: literal content wins, else decode base64. Kept
  # Sensitive because it holds the raw wrap/authz/identity key bytes.
  $_hsm_state_b64_unwrapped = $hsm_mock_state_base64 ? {
    undef     => undef,
    Sensitive => $hsm_mock_state_base64.unwrap,
    default   => $hsm_mock_state_base64,
  }
  $_hsm_state_content_raw = $hsm_mock_state_content ? {
    undef     => undef,
    Sensitive => $hsm_mock_state_content.unwrap,
    default   => $hsm_mock_state_content,
  }
  $hsm_mock_state_content_effective = $_hsm_state_content_raw ? {
    undef   => $_hsm_state_b64_unwrapped ? {
      undef   => undef,
      default => Sensitive(base64('decode', $_hsm_state_b64_unwrapped)),
    },
    default => Sensitive($_hsm_state_content_raw),
  }

  # Host path that maps to $hsm_mock_state_path inside the container. Only used
  # when pinning material; validated above to live under the data volume.
  $hsm_mock_state_host_path = regsubst($hsm_mock_state_path, '\A/var/lib/bvault/data', $data_dir)

  # Pool block of `hsm "yubihsm2" { … }`, built here because EPP lambdas render
  # undef under regent. '' for the per-node topology.
  if $hsm_topology == 'pool' {
    # At most two members, rendered in name order from two fixed slots (no
    # lambdas: they render undef under regent).
    $_hsm_mnames = sort(keys($hsm_members))
    $_hsm_m0n    = $_hsm_mnames[0]
    $_hsm_m0     = $hsm_members[$_hsm_m0n]
    $_hsm_m0_how = $_hsm_m0['gateway'] ? {
      undef   => "connector = \"${_hsm_m0['connector']}\"",
      default => "gateway   = \"${_hsm_m0['gateway']}\"",
    }
    $_hsm_m0_hcl = "  member \"${_hsm_m0n}\" {\n    ${_hsm_m0_how}\n    serial    = \"${_hsm_m0['serial']}\"\n  }\n"
    if length($_hsm_mnames) > 1 {
      $_hsm_m1n    = $_hsm_mnames[1]
      $_hsm_m1     = $hsm_members[$_hsm_m1n]
      $_hsm_m1_how = $_hsm_m1['gateway'] ? {
        undef   => "connector = \"${_hsm_m1['connector']}\"",
        default => "gateway   = \"${_hsm_m1['gateway']}\"",
      }
      $_hsm_m1_hcl = "  member \"${_hsm_m1n}\" {\n    ${_hsm_m1_how}\n    serial    = \"${_hsm_m1['serial']}\"\n  }\n"
    } else {
      $_hsm_m1_hcl = ''
    }
    $_hsm_link_block = $hsm_link ? {
      undef   => '',
      default => "  link {\n    ca_file   = \"${hsm_link['ca_file']}\"\n    cert_file = \"${hsm_link['cert_file']}\"\n    key_file  = \"${hsm_link['key_file']}\"\n  }\n",
    }
    $_hsm_roots_line = $hsm_attestation_roots_file ? {
      undef   => '',
      default => "  attestation_roots_file = \"${hsm_attestation_roots_file}\"\n",
    }
    $_hsm_copies_line = $hsm_min_wrap_copies ? {
      undef   => '',
      default => "  min_wrap_copies = ${hsm_min_wrap_copies}\n",
    }
    $hsm_pool_hcl = "  topology       = \"pool\"\n  credential_dir = \"${hsm_credential_dir}\"\n${_hsm_roots_line}  recovery       = \"${hsm_recovery}\"\n${_hsm_copies_line}${_hsm_m0_hcl}${_hsm_m1_hcl}${_hsm_link_block}"
  } else {
    $hsm_pool_hcl = ''
  }
  # Host path of the pool credential directory (data volume).
  $hsm_credential_host_dir = regsubst($hsm_credential_dir, '^/var/lib/bvault/data', $data_dir)

  # Host path of the YubiHSM password EnvironmentFile.
  $hsm_env_file = "${config_dir}/hsm.env"

  # Effective object ids (undef ⇒ server default; a 0 value is treated as
  # "use default" server-side, so undef here simply omits the key).
  $hsm_object_ids = {
    'auth_key_id'         => $hsm_auth_key_id,
    'wrap_barrier_key_id' => $hsm_wrap_barrier_key_id,
    'wrap_pqc_key_id'     => $hsm_wrap_pqc_key_id,
    'identity_key_id'     => $hsm_identity_key_id,
    'authz_key_id'        => $hsm_authz_key_id,
  }

  # Sub-port warning (rootless cannot bind <1024 by default).
  if $listen_port < 1024 {
    warning("bastionvault: \$listen_port=${listen_port} is privileged. Rootless Podman needs net.ipv4.ip_unprivileged_port_start lowered or use a reverse proxy.")
  }

  # baseapp owns the shared /srv/application-* roots as root:root 0755, so any
  # app user can traverse into its own (app-owned) subdirectory. Including it
  # here (rather than re-declaring the roots ourselves) keeps a single owner of
  # those roots and works whether or not another app module (e.g. ferrogate)
  # also pulls baseapp in. It must run before bastionvault::user, which creates
  # the bastionvault subdirs beneath the roots.
  contain baseapp

  contain bastionvault::install
  contain bastionvault::user
  contain bastionvault::selinux
  contain bastionvault::config
  contain bastionvault::ca_trust
  contain bastionvault::cgroups
  contain bastionvault::service
  contain bastionvault::cli
  contain bastionvault::scripts
  if $oidc_enabled {
    contain bastionvault::oidc
  }

  Class['baseapp']
  -> Class['bastionvault::install']
  -> Class['bastionvault::user']
  -> Class['bastionvault::selinux']
  -> Class['bastionvault::config']
  -> Class['bastionvault::ca_trust']
  -> Class['bastionvault::cgroups']
  -> Class['bastionvault::service']
  -> Class['bastionvault::cli']
  -> Class['bastionvault::scripts']

  if $oidc_enabled {
    Class['bastionvault::scripts'] -> Class['bastionvault::oidc']
  }
}
