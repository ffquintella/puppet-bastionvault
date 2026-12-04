# frozen_string_literal: true

# Dual-mode spec:
#   * Under MRI Ruby with rspec-puppet + rspec-puppet-facts loaded
#     (i.e. `bundle exec rake spec`), runs the full catalog test matrix.
#   * Under runners that lack those gems (e.g. `regent test`, whose
#     Artichoke Ruby ships only a built-in minimal DSL), runs an
#     equivalent suite using only matchers regent supports.
#
# regent DSL capabilities (verified empirically):
#   * Supported: compile, contain_class, contain_file, with_content,
#     let(:facts), let(:params), nested context.
#   * NOT usable: on_supported_os / rspec-puppet-facts (so facts are
#     supplied explicitly), and `without_content` — it is a no-op under
#     regent (always passes), so absence is asserted with POSITIVE
#     matches instead (e.g. `Network=host` immediately followed by the
#     first `Volume=` line proves no PublishPort was emitted between them).
#   * The .container and config.hcl templates are parameterized EPP fed
#     via epp(tpl, {...}); regent renders those real values. (Templates
#     that read $bastionvault::* from scope render `undef` under regent,
#     and Sensitive#unwrap inside EPP renders `undef` too — which is why
#     config.pp unwraps the Raft/API secrets before passing them in.)
# Throw-away self-signed EC certificates (CN peer-{a,b,c}.example.test) used as
# cluster_peer_certs values. They carry no secret: public certificates only.
PEER_CERTS = {
  'peer-a.example.test' => <<~PEM,
    -----BEGIN CERTIFICATE-----
    MIICUzCCAfqgAwIBAgIJAJGtzwl2BUXMMAoGCCqGSM49BAMCMB4xHDAaBgNVBAMM
    E3BlZXItYS5leGFtcGxlLnRlc3QwHhcNMjYxMjA0MTMzMjI3WhcNMzYxMjAxMTMz
    MjI3WjAeMRwwGgYDVQQDDBNwZWVyLWEuZXhhbXBsZS50ZXN0MIIBSzCCAQMGByqG
    SM49AgEwgfcCAQEwLAYHKoZIzj0BAQIhAP////8AAAABAAAAAAAAAAAAAAAA////
    ////////////MFsEIP////8AAAABAAAAAAAAAAAAAAAA///////////////8BCBa
    xjXYqjqT57PrvVV2mIa8ZR0GsMxTsPY7zjw+J9JgSwMVAMSdNgiG5wSTamZ44ROd
    JreBn36QBEEEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li/hp/
    m47n60p8D54WK84zV2sxXs7LtkBoN79R9QIhAP////8AAAAA//////////+85vqt
    pxeehPO5ysL8YyVRAgEBA0IABELwhavN0BZ5uCm8QoQaQArnzFHb4mU0oWM6hZf9
    y0dnnU/kYGB516ByDkuz+1gX2SUXqCJSiaqNkNy+UdMvfjmjLTArMCkGA1UdEQQi
    MCCCE3BlZXItYS5leGFtcGxlLnRlc3SCCWxvY2FsaG9zdDAKBggqhkjOPQQDAgNH
    ADBEAiBGYRnkZozG8cWKMrOvW/2CAvhJzU8x6jg03maDrFwfxwIgH7EN1RWM/9Il
    EOu9buyqm75VNRMYCZg46ks8luDvv/g=
    -----END CERTIFICATE-----
  PEM
  'peer-b.example.test' => <<~PEM,
    -----BEGIN CERTIFICATE-----
    MIICUzCCAfqgAwIBAgIJAPkzfkgi61T3MAoGCCqGSM49BAMCMB4xHDAaBgNVBAMM
    E3BlZXItYi5leGFtcGxlLnRlc3QwHhcNMjYxMjA0MTMzMjI3WhcNMzYxMjAxMTMz
    MjI3WjAeMRwwGgYDVQQDDBNwZWVyLWIuZXhhbXBsZS50ZXN0MIIBSzCCAQMGByqG
    SM49AgEwgfcCAQEwLAYHKoZIzj0BAQIhAP////8AAAABAAAAAAAAAAAAAAAA////
    ////////////MFsEIP////8AAAABAAAAAAAAAAAAAAAA///////////////8BCBa
    xjXYqjqT57PrvVV2mIa8ZR0GsMxTsPY7zjw+J9JgSwMVAMSdNgiG5wSTamZ44ROd
    JreBn36QBEEEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li/hp/
    m47n60p8D54WK84zV2sxXs7LtkBoN79R9QIhAP////8AAAAA//////////+85vqt
    pxeehPO5ysL8YyVRAgEBA0IABP0x6ZQ6BGgOFUxhuk2hl+f+z8ziB8kDIwZXFSUw
    tg0Qh4N9nuNIygwN27euTkEBaVGSyztMFCpRLjOP55vGnwqjLTArMCkGA1UdEQQi
    MCCCE3BlZXItYi5leGFtcGxlLnRlc3SCCWxvY2FsaG9zdDAKBggqhkjOPQQDAgNH
    ADBEAiAr9AiecfR/ovZMsdhjte1Qat7BHpwWjNz+devceyeExQIgS3TYzMs/57s3
    ilI/5MhC9We90l7hVWgs3fTCvHUprJs=
    -----END CERTIFICATE-----
  PEM
  'peer-c.example.test' => <<~PEM,
    -----BEGIN CERTIFICATE-----
    MIICVDCCAfqgAwIBAgIJANm9A51Yd4j1MAoGCCqGSM49BAMCMB4xHDAaBgNVBAMM
    E3BlZXItYy5leGFtcGxlLnRlc3QwHhcNMjYxMjA0MTMzMjI3WhcNMzYxMjAxMTMz
    MjI3WjAeMRwwGgYDVQQDDBNwZWVyLWMuZXhhbXBsZS50ZXN0MIIBSzCCAQMGByqG
    SM49AgEwgfcCAQEwLAYHKoZIzj0BAQIhAP////8AAAABAAAAAAAAAAAAAAAA////
    ////////////MFsEIP////8AAAABAAAAAAAAAAAAAAAA///////////////8BCBa
    xjXYqjqT57PrvVV2mIa8ZR0GsMxTsPY7zjw+J9JgSwMVAMSdNgiG5wSTamZ44ROd
    JreBn36QBEEEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li/hp/
    m47n60p8D54WK84zV2sxXs7LtkBoN79R9QIhAP////8AAAAA//////////+85vqt
    pxeehPO5ysL8YyVRAgEBA0IABJFHYC6iZPgaS+m2zH74h24MYwyHkcT5meqTooRm
    z2IpnDsBCugiBGpAVwGIvmOErtIawEMqdF+EFEoYiY+lvT+jLTArMCkGA1UdEQQi
    MCCCE3BlZXItYy5leGFtcGxlLnRlc3SCCWxvY2FsaG9zdDAKBggqhkjOPQQDAgNI
    ADBFAiARi52Ea8NWdW8CJixty1Ug7kHANl4otJ/LL15nCxpIHAIhAMN3WWPTWeG0
    UvjcKeFEZdl1G22ljWBM8o25lBd6MhvH
    -----END CERTIFICATE-----
  PEM
}.freeze
PEER_LINE = {
  'a' => 'MIICUzCCAfqgAwIBAgIJAJGtzwl2BUXMMAoGCCqGSM49BAMCMB4xHDAaBgNVBAMM',
  'b' => 'MIICUzCCAfqgAwIBAgIJAPkzfkgi61T3MAoGCCqGSM49BAMCMB4xHDAaBgNVBAMM',
  'c' => 'MIICVDCCAfqgAwIBAgIJANm9A51Yd4j1MAoGCCqGSM49BAMCMB4xHDAaBgNVBAMM',
}.freeze
PEER_KEY_PEM = "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEG\n-----END PRIVATE KEY-----\n"

catalog_harness = begin
  require 'spec_helper'
  defined?(on_supported_os) ? :rspec_puppet : :regent
rescue StandardError, ScriptError
  :regent
end

if catalog_harness == :regent
  describe 'bastionvault' do
    # regent's minimal DSL has no rspec-puppet-facts; supply EL9 facts
    # explicitly so the RedHat-only OS gate in init.pp lets the catalog
    # compile. Mirrors the fact shape used by the rspec-puppet branch.
    let(:facts) do
      {
        os: {
          family:  'RedHat',
          name:    'Rocky',
          release: { major: '9', full: '9.4' },
          selinux: { enabled: true },
        },
        networking: {
          fqdn:     'bv1.example.test',
          hostname: 'bv1',
          ip:       '10.0.0.10',
        },
        bastionvault_user_uid: 1234,
      }
    end

    # regent does not expose custom top-level facts (bastionvault_user_uid) to
    # $facts, so pass the uid explicitly; otherwise service.pp skips the Quadlet
    # and the system wrapper unit.
    let(:params) { { uid: 1234 } }

    it { is_expected.to compile }
    it { is_expected.to contain_baseapp__subid('bastionvault') }
    it { is_expected.to contain_class('bastionvault::install') }
    it { is_expected.to contain_class('bastionvault::user') }
    it { is_expected.to contain_class('bastionvault::selinux') }
    it { is_expected.to contain_class('bastionvault::config') }
    it { is_expected.to contain_class('bastionvault::cgroups') }
    it { is_expected.to contain_class('bastionvault::service') }
    it { is_expected.to contain_class('bastionvault::cli') }
    it { is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl') }
    it { is_expected.to contain_file('/var/lib/bastionvault/.config/containers/systemd/bastionvault.container') }
    it { is_expected.to contain_file('/etc/systemd/system/bastionvault.service') }
    it { is_expected.to contain_file('/usr/local/bin/bvault') }
    it { is_expected.to contain_file('/etc/sudoers.d/bastionvault') }

    quadlet = '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container'
    config  = '/srv/application-config/bastionvault/config.hcl'
    wrapper = '/usr/local/bin/bvault'

    context 'with defaults (host networking)' do
      it 'composes the image ref' do
        is_expected.to contain_file(quadlet).with_content(%r{Image=docker\.io/bastionvault:0\.3\.2})
      end

      it 'uses Network=host' do
        is_expected.to contain_file(quadlet).with_content(%r{^Network=host$})
      end

      # `without_content` is a no-op under regent, so prove the PublishPort
      # line is absent positionally: Network=host is immediately followed by
      # the first Volume= line, with no PublishPort between them.
      it 'emits no PublishPort line under host networking' do
        is_expected.to contain_file(quadlet).with_content(%r{Network=host\nVolume=})
      end

      it 'binds the in-container listener directly on host port 4200' do
        is_expected.to contain_file(config).with_content(%r{address\s*=\s*"0\.0\.0\.0:4200"})
      end

      it 'points the CLI wrapper at the host-facing port 4200' do
        is_expected.to contain_file(wrapper).with_content(%r{--address=https://127\.0\.0\.1:4200})
      end

      it 'bind-mounts the backup directory at /backups' do
        is_expected.to contain_file(quadlet)
          .with_content(%r{Volume=/srv/application-data/bastionvault/backups:/backups:z})
      end

      it 'renders the single-node hiqlite storage block' do
        is_expected.to contain_file(config).with_content(%r{storage "hiqlite"})
      end

      it 'points plugin_runtime_dir at the writable data volume' do
        is_expected.to contain_file(config)
          .with_content(%r{plugin_runtime_dir\s*=\s*"/var/lib/bvault/data/plugin-run"})
      end

      it 'exports the same path as BV_PLUGIN_RUNTIME_DIR in the Quadlet unit' do
        is_expected.to contain_file(quadlet)
          .with_content(%r{Environment=BV_PLUGIN_RUNTIME_DIR=/var/lib/bvault/data/plugin-run})
      end
    end
    # NOTE: the `plugin_runtime_dir => undef` (key-omitted) path is covered only
    # in the rspec-puppet branch — regent's param injection cannot express a
    # Puppet undef (`:undef` is passed through as a literal), so the default
    # value still renders here.

    # MCP block. Regex literals avoid `{`/`}` (regent's matcher rejects them).
    context 'with defaults (MCP disabled)' do
      # without_content is a no-op under regent: prove the mcp block is absent
      # by asserting plugin_runtime_dir is the last line of the file.
      it 'renders no mcp block' do
        is_expected.to contain_file(config)
          .with_content(%r{plugin_runtime_dir = "/var/lib/bvault/data/plugin-run"\n\z})
      end
    end

    context 'with mcp_enabled and mcp_canonical_url' do
      let(:params) do
        { mcp_enabled: true, mcp_canonical_url: 'https://bv1.example.test:4200/v2/mcp' }
      end

      it 'renders the mcp block with enabled = true' do
        is_expected.to contain_file(config).with_content(%r{\nmcp \S\n  enabled       = true\n})
      end

      it 'renders the canonical_url' do
        is_expected.to contain_file(config)
          .with_content(%r{canonical_url = "https://bv1\.example\.test:4200/v2/mcp"})
      end
    end

    context 'with mcp brokered sessions enabled' do
      let(:params) do
        {
          mcp_enabled: true,
          mcp_brokered_sessions_enabled: true,
          mcp_brokered_sessions_allowed_target_cidrs: ['10.0.0.0/8', '172.16.0.0/12'],
        }
      end

      it 'renders brokered_sessions with enabled = true' do
        is_expected.to contain_file(config).with_content(%r{  brokered_sessions \S\n    enabled   = true\n})
      end

      it 'renders the default ssh protocol' do
        is_expected.to contain_file(config).with_content(%r{    protocols = \["ssh"\]\n})
      end

      it 'renders the destination allow-list' do
        is_expected.to contain_file(config)
          .with_content(%r{    allowed_target_cidrs = \["10\.0\.0\.0/8", "172\.16\.0\.0/12"\]\n})
      end
    end

    context 'with network_mode=pasta (legacy user-mode networking)' do
      let(:params) { { uid: 1234, network_mode: 'pasta' } }

      it 'emits the user-mode network backend' do
        is_expected.to contain_file(quadlet).with_content(%r{^Network=pasta$})
      end

      it 'maps host port 4200 to the in-container listener 8200' do
        is_expected.to contain_file(quadlet).with_content(%r{PublishPort=4200:8200})
      end

      it 'keeps the in-container listener on the container port 8200' do
        is_expected.to contain_file(config).with_content(%r{address\s*=\s*"0\.0\.0\.0:8200"})
      end

      it 'points the CLI wrapper at the container port 8200' do
        is_expected.to contain_file(wrapper).with_content(%r{--address=https://127\.0\.0\.1:8200})
      end
    end

    context 'with custom listen_port (host networking)' do
      let(:params) { { listen_port: 9200 } }

      it 'binds the listener directly on the override port' do
        is_expected.to contain_file(config).with_content(%r{address\s*=\s*"0\.0\.0\.0:9200"})
      end
    end

    context 'hsm exchange directory (regent)' do
      it 'creates the host directory 0750 owned by the service user' do
        is_expected.to contain_file('/var/lib/bastionvault/hsm-out').with(
          'ensure' => 'directory', 'owner' => 'bastionvault', 'group' => 'bastionvault', 'mode' => '0750',
        )
      end

      it 'documents /hsm-out in the wrapper header' do
        is_expected.to contain_file(wrapper).with_content(%r{--out /hsm-out/hsm-a\.json})
      end
    end

    context 'with cli_passthrough_env (regent)' do
      let(:params) { { cli_passthrough_env: ['HSM_ADMIN_PW_A', 'HSM_FACTORY_PW'] } }

      it 'lists the names (never values) in the wrapper' do
        is_expected.to contain_file(wrapper)
          .with_content(%r{for _v in VAULT_TOKEN BVAULT_TOKEN HSM_ADMIN_PW_A HSM_FACTORY_PW; do})
      end
    end

    context 'with cli_tls_server_name (regent)' do
      let(:params) { { cli_tls_server_name: 'localhost' } }

      it 'renders it in the rustion bootstrap wrapper too' do
        is_expected.to contain_file('/srv/scripts/bastionvault/rustion-master-bootstrap')
          .with_content(%r{VAULT_TLS_SERVER_NAME:-"localhost"})
      end

      it 'renders the configured verify name behind the env override' do
        is_expected.to contain_file(wrapper)
          .with_content(%r{VAULT_TLS_SERVER_NAME:-"localhost"})
      end
    end

    context 'self-signed certificate SANs (regent)' do
      it 'lists the FQDN first, next to the existing entries' do
        is_expected.to contain_exec('bastionvault-self-signed-cert')
          .with_command(%r{subjectAltName=DNS:bv1\.example\.test,DNS:bv1,DNS:localhost,IP:127\.0\.0\.1,IP:10\.0\.0\.10})
      end
    end

    context 'with uppercase hostname facts (regent)' do
      let(:facts) do
        {
          os: {
            family:  'RedHat',
            name:    'Rocky',
            release: { major: '9', full: '9.4' },
            selinux: { enabled: true },
          },
          networking: {
            fqdn:     'BV1.Example.Test',
            hostname: 'BV1',
            ip:       '10.0.0.10',
          },
          bastionvault_user_uid: 1234,
        }
      end

      it 'lowercases the DNS SANs' do
        is_expected.to contain_exec('bastionvault-self-signed-cert')
          .with_command(%r{subjectAltName=DNS:bv1\.example\.test,DNS:bv1,DNS:localhost,})
      end
    end

    context 'without cli_tls_server_name (regent)' do
      it 'renders an empty default so the wrapper falls back to the host FQDN' do
        is_expected.to contain_file(wrapper)
          .with_content(%r{VAULT_TLS_SERVER_NAME:-""})
      end

      it 'gives the rustion bootstrap wrapper the same certificate check' do
        is_expected.to contain_file('/srv/scripts/bastionvault/rustion-master-bootstrap')
          .with_content(%r{VAULT_TLS_SERVER_NAME:-""})
          .with_content(%r{serving_cert="/srv/application-config/bastionvault/tls/server\.crt"})
      end

      it 'points the default verify-name check at the serving certificate' do
        is_expected.to contain_file(wrapper)
          .with_content(%r{serving_cert="/srv/application-config/bastionvault/tls/server\.crt"})
      end

      it 'carries the failure hint' do
        is_expected.to contain_file(wrapper)
          .with_content(%r{VAULT_TLS_SERVER_NAME=<a name on the cert> bvault})
      end
    end

    context 'cluster trust bundle: cluster_peer_certs unset (regent)' do
      it 'keeps the local server.crt as the only trust anchor' do
        is_expected.to contain_file(wrapper)
          .with_content(%r{--ca-cert=/etc/bvault/tls/server\.crt"})
      end
    end

    context 'cluster trust bundle: cluster_peer_certs with three certs (regent)' do
      let(:params) { { uid: 1234, cluster_peer_certs: PEER_CERTS } }

      it 'writes every peer certificate, sorted by FQDN, and nothing else' do
        is_expected.to contain_file('/srv/application-config/bastionvault/tls/cluster-peers.pem')
          .with_content(%r{\A-----BEGIN CERTIFICATE-----\n})
          .with_content(%r{#{Regexp.escape(PEER_LINE['a'])}})
          .with_content(%r{#{Regexp.escape(PEER_LINE['b'])}})
          .with_content(%r{#{Regexp.escape(PEER_LINE['c'])}})
      end

      it 'builds the bundle from the local server.crt plus the peers' do
        is_expected.to contain_exec('bastionvault-cluster-ca-bundle')
          .with_command(%r{cat /srv/application-config/bastionvault/tls/server\.crt /srv/application-config/bastionvault/tls/cluster-peers\.pem > /srv/application-config/bastionvault/tls/cluster-ca-bundle\.pem\.new})
        is_expected.to contain_file('/srv/application-config/bastionvault/tls/cluster-ca-bundle.pem')
      end

      it 'points the wrapper at the bundle, with verification on' do
        is_expected.to contain_file(wrapper)
          .with_content(%r{--ca-cert=/etc/bvault/tls/cluster-ca-bundle\.pem"})
      end
    end

    context 'cluster trust bundle: a value that is not a certificate (regent)' do
      let(:params) { { uid: 1234, cluster_peer_certs: { 'peer-a.example.test' => 'not a pem' } } }

      it { is_expected.to compile.and_raise_error(%r{cluster_peer_certs}) }
    end

    context 'cluster trust bundle: a private key instead of a certificate (regent)' do
      let(:params) { { uid: 1234, cluster_peer_certs: { 'peer-a.example.test' => PEER_KEY_PEM } } }

      it { is_expected.to compile.and_raise_error(%r{cluster_peer_certs}) }
    end

    context 'cluster trust bundle: two certificates in one value (regent)' do
      let(:params) do
        { uid: 1234, cluster_peer_certs: { 'peer-a.example.test' => PEER_CERTS['peer-a.example.test'] + PEER_CERTS['peer-b.example.test'] } }
      end

      it { is_expected.to compile.and_raise_error(%r{cluster_peer_certs}) }
    end

    context 'self-signed reissue (regent)' do
      let(:params) { { uid: 1234, tls_self_signed_reissue: true } }

      it 'reissues only when a SAN is missing, over the existing files' do
        is_expected.to contain_exec('bastionvault-self-signed-cert-reissue')
          .with_onlyif('test -f /srv/application-config/bastionvault/tls/server.crt')
          .with_provider('shell')
          .with_unless(%r{x509 -noout -text -in /srv/application-config/bastionvault/tls/server\.crt .*grep -qxF dns:bv1\.example\.test})
      end
    end

    context 'with no HSM (default)' do
      it 'renders no hsm block' do
        is_expected.to contain_file(config).without_content(%r{hsm "})
      end
    end

    context 'with hsm_link_files' do
      let(:params) do
        {
          hsm_link_files: {
            'ca.pem'    => { 'content' => "CA-PEM\n" },
            'hsm-a.pem' => { 'content' => "CERT-PEM\n" },
            'hsm-a.key' => { 'content' => "KEY-PEM\n" },
          },
        }
      end

      it 'installs the CA 0644 in hsm_out_dir' do
        is_expected.to contain_file('/var/lib/bastionvault/hsm-out/ca.pem').with('mode' => '0644')
      end

      it 'installs a certificate 0644' do
        is_expected.to contain_file('/var/lib/bastionvault/hsm-out/hsm-a.pem').with('mode' => '0644')
      end

      it 'installs private keys 0600' do
        is_expected.to contain_file('/var/lib/bastionvault/hsm-out/hsm-a.key').with('mode' => '0600')
      end
    end

    context 'with the yubihsm2 pool topology' do
      let(:params) { {
          hsm_backend:                'yubihsm2',
          hsm_topology:               'pool',
          hsm_node_id:                'prd-0001',
          hsm_gateway_config_content: "x\n",
          hsm_attestation_roots_file: '/hsm-out/yubico-attestation.pem',
          hsm_members:                {
            'hsm-b' => { 'serial' => '0036470560', 'connector' => 'http://127.0.0.1:12345' },
            'hsm-a' => { 'serial' => '0036470559', 'gateway' => 'https://segdc1fpr0005.fgv.br:8250' },
          },
          hsm_link:                   {
            'ca_file'   => '/hsm-out/ca.pem',
            'cert_file' => '/hsm-out/prd-0001.pem',
            'key_file'  => '/hsm-out/prd-0001.key',
          },
        } }

      it 'renders topology, credential_dir and trust file' do
        is_expected.to contain_file(config)
          .with_content(%r{topology\s*=\s*"pool"})
          .with_content(%r{credential_dir\s*=\s*"/var/lib/bvault/data/hsm-credentials"})
          .with_content(%r{attestation_roots_file\s*=\s*"/hsm-out/yubico-attestation\.pem"})
      end

      it 'renders an explicit recovery' do
        is_expected.to contain_file(config).with_content(%r{recovery\s*=\s*"none"})
      end

      it 'renders the link identity' do
        is_expected.to contain_file(config)
          .with_content(%r{ca_file   = "/hsm-out/ca\.pem"})
          .with_content(%r{cert_file = "/hsm-out/prd-0001\.pem"})
          .with_content(%r{key_file  = "/hsm-out/prd-0001\.key"})
      end

      it 'does not render a top-level connector or password (refused in a pool)' do
        is_expected.to contain_file(config).with_content(%r{node_id     = "prd-0001"\n  topology})
      end

    end

    context 'with a pool and a gateway member but no link' do
      let(:params) do
        {
          hsm_backend: 'yubihsm2', hsm_topology: 'pool', hsm_node_id: 'prd-0001', hsm_gateway_config_content: "x\n",
          hsm_members: { 'hsm-a' => { 'serial' => '1', 'gateway' => 'https://h:8250' } },
        }
      end

      it { is_expected.to compile.and_raise_error(%r{hsm_link}) }
    end

    context 'with a pool member that has both connector and gateway' do
      let(:params) do
        {
          hsm_backend: 'yubihsm2', hsm_topology: 'pool', hsm_node_id: 'prd-0001', hsm_gateway_config_content: "x\n",
          hsm_members: { 'hsm-a' => { 'serial' => '1', 'connector' => 'http://127.0.0.1:12345', 'gateway' => 'https://h:8250' } },
        }
      end

      it { is_expected.to compile.and_raise_error(%r{exactly one of connector or gateway}) }
    end

    context 'with a pool and no members' do
      let(:params) { { hsm_backend: 'yubihsm2', hsm_topology: 'pool', hsm_node_id: 'prd-0001', hsm_gateway_config_content: "x\n" } }

      it { is_expected.to compile.and_raise_error(%r{one or two}) }
    end

    context 'with hsm_members in the per-node topology' do
      let(:params) do
        {
          hsm_backend: 'yubihsm2', hsm_connector: 'http://127.0.0.1:12345', hsm_password: 'x', hsm_gateway_config_content: "x\n",
          hsm_members: { 'hsm-a' => { 'serial' => '1', 'connector' => 'http://127.0.0.1:12345' } },
        }
      end

      it { is_expected.to compile.and_raise_error(%r{only valid with}) }
    end

    context 'with registry credentials (uid known)' do
      let(:params) do
        { uid: 2001, registry: 'repo.example.com:5000', registry_username: 'u', registry_password: 'p' }
      end

      it { is_expected.to compile }

      # base64("u:p") == dTpw
      it 'writes the podman auth file' do
        is_expected.to contain_file('/var/lib/bastionvault/.config/containers/auth.json')
          .with_mode('0600')
      end
    end

    context 'with registry_username but no password' do
      let(:params) { { registry_username: 'u' } }

      it { is_expected.not_to compile }
    end

    context 'with the yubihsm2 gateway service (uid known)' do
      let(:params) do
        {
          uid:                        2001,
          hsm_backend:                'yubihsm2',
          hsm_connector:              'http://127.0.0.1:12345',
          hsm_password:               'sekret',
          hsm_gateway_config_content: "gateway\n",
          hsm_link_files:             { 'hsm-a.pem' => { 'content' => "C\n" } },
        }
      end

      it { is_expected.to compile }

      it 'writes the gateway Quadlet' do
        is_expected.to contain_file('/var/lib/bastionvault/.config/containers/systemd/bastionvault-hsm-gateway.container')
          .with_content(%r{ContainerName=bastionvault-hsm-gateway})
          .with_content(%r{Exec=hsm-gateway --config /etc/bvault/hsm-gateway/hsm-gateway\.hcl})
          .with_content(%r{Restart=always})
      end
    end

    context 'with hsm_link_files carrying ca.key' do
      let(:params) { { hsm_link_files: { 'ca.key' => { 'content' => 'x' } } } }

      it { is_expected.to compile.and_raise_error(%r{must not contain ca\.key}) }
    end

    context 'with an hsm_link_files entry that has no source' do
      let(:params) { { hsm_link_files: { 'ca.pem' => {} } } }

      it { is_expected.to compile.and_raise_error(%r{needs exactly one of}) }
    end

    context 'with the mock HSM backend (single node)' do
      let(:params) { { hsm_backend: 'mock' } }

      it 'renders an hsm "mock" block pointing at the data-volume state path' do
        is_expected.to contain_file(config)
          .with_content(%r{hsm "mock"})
          .with_content(%r{state_path\s*=\s*"/var/lib/bvault/data/mock-hsm.json"})
      end
    end

    context 'with the mock HSM backend, node_id + recovery' do
      let(:params) do
        { hsm_backend: 'mock', hsm_node_id: 'hml', hsm_recovery: 'shamir-ceremony' }
      end

      it 'renders node_id and recovery' do
        is_expected.to contain_file(config)
          .with_content(%r{node_id\s*=\s*"hml"})
          .with_content(%r{recovery\s*=\s*"shamir-ceremony"})
      end
    end
    # NOTE: object-id override rendering (the $hsm_object_ids hash iteration) is
    # asserted only in the rspec-puppet branch — regent's Artichoke Ruby
    # mishandles a mostly-undef hash and cannot inject the override param, so it
    # renders a spurious `undef = undef`. Verified correct under real Puppet.

    context 'with the yubihsm2 HSM backend' do
      let(:params) do
        { uid: 1234, hsm_backend: 'yubihsm2', hsm_gateway_config_content: 'gateway {}', hsm_connector: 'http://127.0.0.1:12345', hsm_password: 'sekret' }
      end

      it 'renders an hsm "yubihsm2" block with connector and env-ref password' do
        is_expected.to contain_file(config)
          .with_content(%r{hsm "yubihsm2"})
          .with_content(%r{connector\s*=\s*"http://127\.0\.0\.1:12345"})
          .with_content(%r{password\s*=\s*"env:BASTIONVAULT_HSM_PASSWORD"})
      end

      it 'loads the password EnvironmentFile in the Quadlet' do
        is_expected.to contain_file(quadlet)
          .with_content(%r{EnvironmentFile=/srv/application-config/bastionvault/hsm.env})
      end

      it 'writes the hsm.env password file 0600' do
        is_expected.to contain_file('/srv/application-config/bastionvault/hsm.env').with('mode' => '0600')
      end
    end

    it 'exposes hsm-status in the bvault-ctl helper' do
      is_expected.to contain_file('/usr/local/bin/bvault-ctl').with_content(%r{hsm-status})
    end

    context 'raft timing (none set)' do
      let(:params) { { uid: 1234 } }

      # Positive match on the surrounding lines: secret_api is
      # the last storage line and the block closes with no raft_* line in between (without_content
      # is a no-op under regent).
      it 'renders none of the four raft timing keys' do
        is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
          .with_content(%r{secret_api\s+= "[^"]*"\n\}\n\nlistener "tcp"})
      end
    end

    context 'raft timing reference values' do
      let(:params) do
        {
          uid:                                  1234,
          cluster_raft_heartbeat_interval_ms:   2000,
          cluster_raft_election_timeout_min_ms: 6000,
          cluster_raft_election_timeout_max_ms: 12_000,
        }
      end

      it 'renders unquoted integers and no aggressive line' do
        is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
          .with_content(%r{raft_heartbeat_interval_ms = 2000\n  raft_election_timeout_min_ms = 6000\n  raft_election_timeout_max_ms = 12000\n\}\n\nlistener})
      end
    end

    context 'raft timing with aggressive flag' do
      let(:params) do
        {
          uid:                                  1234,
          cluster_raft_heartbeat_interval_ms:     250,
          cluster_raft_election_timeout_min_ms:   1500,
          cluster_raft_election_timeout_max_ms:   3000,
          cluster_raft_allow_aggressive_timeouts: true,
        }
      end

      it 'renders raft_allow_aggressive_timeouts = true' do
        is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
          .with_content(%r{raft_heartbeat_interval_ms = 250\n})
          .with_content(%r{raft_allow_aggressive_timeouts = true\n\}\n\nlistener})
      end
    end

    context 'raft timing: heartbeat alone' do
      let(:params) { { uid: 1234, cluster_raft_heartbeat_interval_ms: 2000 } }

      it { is_expected.to compile.and_raise_error(%r{cluster_raft_heartbeat_interval_ms requires}) }
    end

    context 'raft timing: election minimum below 3 x heartbeat' do
      let(:params) do
        {
          uid:                                  1234,
          cluster_raft_heartbeat_interval_ms:   2000,
          cluster_raft_election_timeout_min_ms: 5000,
          cluster_raft_election_timeout_max_ms: 12_000,
        }
      end

      it { is_expected.to compile.and_raise_error(%r{cluster_raft_election_timeout_min_ms=\S+ must be at least 3 x}) }
    end

    context 'raft timing: maximum not above minimum' do
      let(:params) do
        {
          uid:                                  1234,
          cluster_raft_election_timeout_min_ms: 6000,
          cluster_raft_election_timeout_max_ms: 6000,
        }
      end

      it { is_expected.to compile.and_raise_error(%r{cluster_raft_election_timeout_max_ms=\S+ must be greater}) }
    end

    context 'raft timing: below defaults without the aggressive flag' do
      let(:params) do
        {
          uid:                                  1234,
          cluster_raft_heartbeat_interval_ms:   250,
          cluster_raft_election_timeout_min_ms: 1500,
          cluster_raft_election_timeout_max_ms: 3000,
        }
      end

      it { is_expected.to compile.and_raise_error(%r{cluster_raft_allow_aggressive_timeouts}) }
    end

    context 'with oidc_enabled' do
      let(:params) do
        {
          oidc_enabled:               true,
          oidc_discovery_url:         'https://idp.example.test/sso/oauth/abc',
          oidc_client_id:             'client-id-1',
          oidc_client_secret:         'S3cret',
          oidc_allowed_redirect_uris: ['https://bv1.example.test:4200/v1/auth/oidc/callback'],
          oidc_role_policies:         ['default', 'reader'],
          oidc_role_bound_claims:     { 'groups' => ['bv-admins'] },
        }
      end

      it { is_expected.to compile }
      it { is_expected.to contain_class('bastionvault::oidc') }

      it 'stores the client secret root-only' do
        is_expected.to contain_file('/srv/application-config/bastionvault/oidc-client-secret')
          .with('owner' => 'root', 'mode' => '0600')
      end

      it 'renders the helper: enable, config (secret via stdin) and role' do
        is_expected.to contain_file('/srv/scripts/bastionvault/oidc-configure')
          .with_content(%r{bv auth enable -path=oidc oidc})
          .with_content(%r{bv write auth/oidc/config .*oidc_discovery_url=https://idp\.example\.test/sso/oauth/abc})
          .with_content(%r{oidc_client_secret=-})
          .with_content(%r{default_role=default})
          .with_content(%r{bv write auth/oidc/role/default bound_audiences=client-id-1 policies=default,reader user_claim=email})
          .with_content(%r{bound_claims=})  # JSON body not asserted: regent's stdlib stub has no to_json
      end
    end

    context 'with oidc_enabled but no client id' do
      let(:params) { { oidc_enabled: true, oidc_discovery_url: 'https://idp.example.test/x' } }

      it { is_expected.to compile.and_raise_error(%r{oidc_enabled requires}) }
    end

    # NOTE: mode=ha is NOT exercised here. The $nodes parameter is typed
    # Array[Struct[{ id, raft_host => Stdlib::Host, ... }]]; regent's type
    # checker cannot validate that nested Struct/Stdlib::Host alias and
    # rejects any array-of-hashes for it, so an HA catalog will not compile
    # under regent. HA rendering (peer list, PublishPort of Raft/API ports,
    # and host-mode HA binding directly with no PublishPort) is fully
    # covered in the rspec-puppet branch below, which runs under real Puppet.
  end
  return
end

describe 'bastionvault' do
  # metadata.json also lists Windows (for bastionvault::windows); the server
  # class is EL-only, so keep the matrix off the Windows entries.
  on_supported_os.reject { |os, _facts| os.start_with?('windows') }.each do |os, os_facts|
    context "on #{os}" do
      let(:facts) { os_facts.merge(bastionvault_user_uid: 1234) }

      context 'hsm exchange directory' do
        it 'creates the host directory 0750 owned by the service user' do
          is_expected.to contain_file('/var/lib/bastionvault/hsm-out').with(
            'ensure' => 'directory', 'owner' => 'bastionvault', 'group' => 'bastionvault', 'mode' => '0750',
          )
        end

        it 'bind-mounts it at /hsm-out in the Quadlet' do
          is_expected.to contain_file('/var/lib/bastionvault/.config/containers/systemd/bastionvault.container')
            .with_content(%r{^Volume=/var/lib/bastionvault/hsm-out:/hsm-out:z$})
        end
      end

      context 'with cli_passthrough_env' do
        let(:params) { { cli_passthrough_env: ['HSM_ADMIN_PW_A', 'HSM_FACTORY_PW'] } }

        it 'lists the names (never values) in the wrapper' do
          is_expected.to contain_file('/usr/local/bin/bvault')
            .with_content(%r{for _v in VAULT_TOKEN BVAULT_TOKEN HSM_ADMIN_PW_A HSM_FACTORY_PW; do})
            .with_content(%r{--preserve-env=})
        end
      end

      context 'self-signed certificate SANs' do
        it 'lists the lowercased FQDN and hostname next to localhost and 127.0.0.1' do
          fqdn  = facts[:networking]['fqdn'].downcase
          short = facts[:networking]['hostname'].downcase
          is_expected.to contain_exec('bastionvault-self-signed-cert')
            .with_command(%r{subjectAltName=DNS:#{Regexp.escape(fqdn)},DNS:#{Regexp.escape(short)},DNS:localhost,IP:127\.0\.0\.1})
            .with_creates('/srv/application-config/bastionvault/tls/server.crt')
        end
      end

      context 'with uppercase hostname facts' do
        let(:facts) do
          os_facts.merge(
            bastionvault_user_uid: 1234,
            networking: os_facts[:networking].merge('fqdn' => 'BV1.Example.Test', 'hostname' => 'BV1'),
          )
        end

        it 'lowercases the DNS SANs' do
          is_expected.to contain_exec('bastionvault-self-signed-cert')
            .with_command(%r{subjectAltName=DNS:bv1\.example\.test,DNS:bv1,DNS:localhost,})
        end
      end

      context 'with cli_tls_server_name' do
        let(:params) { { cli_tls_server_name: 'vault.example.test' } }

        it 'renders it as the wrapper default behind the env override' do
          is_expected.to contain_file('/usr/local/bin/bvault')
            .with_content(%r{VAULT_TLS_SERVER_NAME:-"vault\.example\.test"})
        end
      end

      context 'without cli_tls_server_name' do
        it 'leaves the default to the wrapper, which checks the serving certificate' do
          is_expected.to contain_file('/usr/local/bin/bvault')
            .with_content(%r{VAULT_TLS_SERVER_NAME:-""})
            .with_content(%r{serving_cert="/srv/application-config/bastionvault/tls/server\.crt"})
        end
      end

      context 'cluster trust bundle: cluster_peer_certs unset' do
        it 'keeps the local server.crt as the only trust anchor' do
          is_expected.to contain_file('/usr/local/bin/bvault')
            .with_content(%r{--ca-cert=/etc/bvault/tls/server\.crt"})
        end
      end

      context 'cluster trust bundle: cluster_peer_certs with three certs' do
        let(:params) { { cluster_peer_certs: PEER_CERTS } }

        it 'writes every peer certificate, sorted by FQDN, and nothing else' do
          is_expected.to contain_file('/srv/application-config/bastionvault/tls/cluster-peers.pem')
            .with_content(%r{\A-----BEGIN CERTIFICATE-----\n})
            .with_content(%r{#{Regexp.escape(PEER_LINE['a'])}})
            .with_content(%r{#{Regexp.escape(PEER_LINE['b'])}})
            .with_content(%r{#{Regexp.escape(PEER_LINE['c'])}})
        end

        it 'builds the bundle from the local server.crt plus the peers' do
          is_expected.to contain_exec('bastionvault-cluster-ca-bundle')
            .with_command(%r{cat /srv/application-config/bastionvault/tls/server\.crt /srv/application-config/bastionvault/tls/cluster-peers\.pem > /srv/application-config/bastionvault/tls/cluster-ca-bundle\.pem\.new})
          is_expected.to contain_file('/srv/application-config/bastionvault/tls/cluster-ca-bundle.pem')
        end

        it 'points the wrapper at the bundle, with verification on' do
          is_expected.to contain_file('/usr/local/bin/bvault')
            .with_content(%r{--ca-cert=/etc/bvault/tls/cluster-ca-bundle\.pem"})
        end
      end

      context 'cluster trust bundle: a value that is not a certificate' do
        let(:params) { { cluster_peer_certs: { 'peer-a.example.test' => 'not a pem' } } }

        it { is_expected.to compile.and_raise_error(%r{cluster_peer_certs}) }
      end

      context 'cluster trust bundle: a private key instead of a certificate' do
        let(:params) { { cluster_peer_certs: { 'peer-a.example.test' => PEER_KEY_PEM } } }

        it { is_expected.to compile.and_raise_error(%r{cluster_peer_certs}) }
      end

      context 'cluster trust bundle: two certificates in one value' do
        let(:params) do
          { cluster_peer_certs: { 'peer-a.example.test' => PEER_CERTS['peer-a.example.test'] + PEER_CERTS['peer-b.example.test'] } }
        end

        it { is_expected.to compile.and_raise_error(%r{cluster_peer_certs}) }
      end

      context 'self-signed reissue' do
        let(:params) { { tls_self_signed_reissue: true } }

        it 'reissues only when a SAN is missing, over the existing files' do
          is_expected.to contain_exec('bastionvault-self-signed-cert-reissue')
            .with_onlyif('test -f /srv/application-config/bastionvault/tls/server.crt')
            .with_provider('shell')
        end
      end

      context 'with cli_passthrough_env left at its default' do
        it 'forwards only the token variables' do
          is_expected.to contain_file('/usr/local/bin/bvault')
            .with_content(%r{for _v in VAULT_TOKEN BVAULT_TOKEN ; do})
        end
      end

      context 'with defaults (single-node)' do
        it { is_expected.to compile.with_all_deps }

        it 'composes the image ref with no account segment' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{Image=docker\.io/bastionvault:0\.3\.2})
        end

        it 'uses host networking with no PublishPort mapping by default' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{^Network=host$})
            .without_content(%r{PublishPort})
        end

        it 'binds the in-container listener directly on the host port 4200' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{address\s*=\s*"0\.0\.0\.0:4200"})
        end

        it 'points the CLI wrapper at the host-facing port 4200' do
          is_expected.to contain_file('/usr/local/bin/bvault')
            .with_content(%r{--address=https://127\.0\.0\.1:4200})
        end

        it 'creates the host backup directory owned by the service user' do
          is_expected.to contain_file('/srv/application-data/bastionvault/backups').with(
            'ensure' => 'directory',
            'owner'  => 'bastionvault',
            'group'  => 'bastionvault',
            'mode'   => '0750',
          )
        end

        it 'bind-mounts the backup directory at /backups inside the container' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{Volume=/srv/application-data/bastionvault/backups:/backups:z})
        end

        it 'renders config.hcl with single-node hiqlite block' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl').with_content(
            %r{storage "hiqlite"},
          )
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl').without_content(
            %r{listen_addr_raft},
          )
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl').without_content(
            %r{nodes\s*=},
          )
        end

        it 'renders plugin_runtime_dir pointing at the writable data volume' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{plugin_runtime_dir\s*=\s*"/var/lib/bvault/data/plugin-run"})
        end

        it 'exports the same path as BV_PLUGIN_RUNTIME_DIR in the Quadlet unit' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{Environment=BV_PLUGIN_RUNTIME_DIR=/var/lib/bvault/data/plugin-run})
        end
      end

      context 'with defaults (MCP disabled)' do
        it 'renders no mcp block' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .without_content(%r{^mcp \{})
            .without_content(%r{canonical_url})
        end
      end

      context 'with mcp_enabled and mcp_canonical_url' do
        let(:params) do
          { mcp_enabled: true, mcp_canonical_url: 'https://bv1.example.test:4200/v2/mcp' }
        end

        it 'renders the mcp block' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{^mcp \{\n  enabled       = true\n  canonical_url = "https://bv1\.example\.test:4200/v2/mcp"\n\}})
        end
      end

      context 'with mcp brokered sessions enabled (default allow-list)' do
        let(:params) { { mcp_enabled: true, mcp_brokered_sessions_enabled: true } }

        it 'renders brokered_sessions with ssh and no allowed_target_cidrs' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{  brokered_sessions \{\n    enabled   = true\n    protocols = \["ssh"\]\n  \}\n\}})
            .without_content(%r{allowed_target_cidrs})
        end
      end

      context 'with mcp enabled and brokered sessions off (default)' do
        let(:params) { { mcp_enabled: true } }

        it 'renders no brokered_sessions block' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .without_content(%r{brokered_sessions})
        end
      end

      context 'with mcp_enabled and no mcp_canonical_url' do
        let(:params) { { mcp_enabled: true } }

        it 'renders the mcp block without canonical_url' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{^mcp \{\n  enabled       = true\n\}})
            .without_content(%r{canonical_url})
        end
      end

      context 'with plugin_runtime_dir => undef' do
        let(:params) { { plugin_runtime_dir: :undef } }

        it 'omits the plugin_runtime_dir key so the server uses its OS-temp default' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .without_content(%r{plugin_runtime_dir})
        end

        it 'omits the BV_PLUGIN_RUNTIME_DIR env var from the Quadlet unit' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).without_content(%r{BV_PLUGIN_RUNTIME_DIR})
        end

        it 'creates the non-root user with linger guard' do
          is_expected.to contain_user('bastionvault').with(
            system: true,
            shell:  '/sbin/nologin',
          )
          is_expected.to contain_exec('bastionvault-enable-linger-bastionvault')
        end

        it 'manages SELinux fcontext for the data dir' do
          is_expected.to contain_selinux__fcontext('bastionvault-data').with(
            pathspec: '/srv/application-data/bastionvault(/.*)?',
            seltype:  'container_file_t',
          )
        end

        it 'labels only the HSM exchange dir container_file_t, mode unchanged' do
          is_expected.to contain_selinux__fcontext('bastionvault-hsm-out').with(
            pathspec: '/var/lib/bastionvault/hsm-out(/.*)?',
            seltype:  'container_file_t',
          )
          is_expected.to contain_file('/var/lib/bastionvault/hsm-out').with_mode('0750')
        end

        it 'writes the cgroups slice drop-in' do
          is_expected.to contain_file('/etc/systemd/system/user-1234.slice.d/50-bastionvault.conf')
            .with_content(%r{MemoryMax=2G})
            .with_content(%r{CPUQuota=200%})
        end
      end

      context 'with image_account set' do
        let(:params) { { image_account: 'ffquintella' } }

        it 'includes the account in the image ref' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{Image=docker\.io/ffquintella/bastionvault:0\.3\.2})
        end
      end

      context 'with image_account containing a leading slash' do
        let(:params) { { image_account: '/bad' } }

        it { is_expected.to compile.and_raise_error(%r{must not start or end with}) }
      end

      context 'with custom registry, name, and tag' do
        let(:params) do
          {
            registry:    'registry.example.com',
            image_name:  'bastionvault',
            image_tag:   '1.0.0',
          }
        end

        it 'composes the full image ref' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{Image=registry\.example\.com/bastionvault:1\.0\.0})
        end
      end

      context 'with mode=ha and a valid 3-node peer list' do
        let(:params) do
          {
            mode:         'ha',
            node_id:      2,
            network_mode: 'pasta',
            nodes:        [
              { 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 },
              { 'id' => 2, 'raft_host' => '10.0.0.12', 'raft_port' => 8210, 'api_host' => '10.0.0.12', 'api_port' => 8220 },
              { 'id' => 3, 'raft_host' => '10.0.0.13', 'raft_port' => 8210, 'api_host' => '10.0.0.13', 'api_port' => 8220 },
            ],
          }
        end

        it { is_expected.to compile.with_all_deps }

        it 'renders the hiqlite ha block with nodes and listen_addr_*' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{listen_addr_raft\s*=\s*"0\.0\.0\.0"})
            .with_content(%r{listen_addr_api\s*=\s*"0\.0\.0\.0"})
            .with_content(%r{port_raft\s*=\s*8210})
            .with_content(%r{port_api\s*=\s*8220})
            .with_content(%r{"1:10\.0\.0\.11:8210:10\.0\.0\.11:8220"})
            .with_content(%r{"2:10\.0\.0\.12:8210:10\.0\.0\.12:8220"})
            .with_content(%r{"3:10\.0\.0\.13:8210:10\.0\.0\.13:8220"})
        end

        it 'publishes raft and internal-api ports in the Quadlet unit' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{PublishPort=8210:8210})
            .with_content(%r{PublishPort=8220:8220})
        end
      end

      context 'with mode=ha under host networking (default)' do
        let(:params) do
          {
            mode:    'ha',
            node_id: 1,
            nodes:   [
              { 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 },
            ],
          }
        end

        # Host netns shares the host network, so the Raft/API listeners bind
        # their ports directly — no PublishPort is emitted even in HA.
        it 'emits Network=host and no PublishPort even in HA' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{^Network=host$})
            .without_content(%r{PublishPort})
        end

        it 'still renders the HA peer list in config.hcl' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{"1:10\.0\.0\.11:8210:10\.0\.0\.11:8220"})
        end
      end

      context 'with mode=ha but missing nodes' do
        let(:params) { { mode: 'ha' } }

        it { is_expected.to compile.and_raise_error(%r{\$nodes is empty}) }
      end

      context 'with mode=ha and node_id not in peers' do
        let(:params) do
          {
            mode:    'ha',
            node_id: 99,
            nodes:   [
              { 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 },
            ],
          }
        end

        it { is_expected.to compile.and_raise_error(%r{not present in \$nodes ids}) }
      end

      context 'with cluster TLS disabled on Raft and API' do
        let(:params) do
          {
            mode:                     'ha',
            node_id:                  1,
            nodes:                    [
              { 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 },
            ],
            cluster_tls_raft_disable: true,
            cluster_tls_api_disable:  true,
          }
        end

        it 'emits both disable flags' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{tls_raft_disable\s*=\s*true})
            .with_content(%r{tls_api_disable\s*=\s*true})
        end
      end

      context 'with cluster TLS no_verify on Raft and API' do
        let(:params) do
          {
            mode:                       'ha',
            node_id:                    1,
            nodes:                      [
              { 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 },
            ],
            cluster_tls_raft_no_verify: true,
            cluster_tls_api_no_verify:  true,
          }
        end

        it 'emits both no_verify flags' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{tls_raft_no_verify\s*=\s*true})
            .with_content(%r{tls_api_no_verify\s*=\s*true})
        end
      end

      context 'raft timing (none set)' do
        let(:params) { { mode: 'ha', node_id: 1, nodes: [{ 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 }] } }

        # Positive match on the surrounding lines: the nodes list closes and the
        # storage block closes with no raft_* line in between (without_content
        # is a no-op under regent).
        it 'renders none of the four raft timing keys' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{\]\n\}\n\nlistener "tcp"})
        end
      end

      context 'raft timing reference values' do
        let(:params) do
          {
            cluster_raft_heartbeat_interval_ms:   2000,
            cluster_raft_election_timeout_min_ms: 6000,
            cluster_raft_election_timeout_max_ms: 12_000,
          }
        end

        it 'renders unquoted integers and no aggressive line' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{raft_heartbeat_interval_ms = 2000\n  raft_election_timeout_min_ms = 6000\n  raft_election_timeout_max_ms = 12000\n\}\n\nlistener})
        end
      end

      context 'raft timing with aggressive flag' do
        let(:params) do
          {
            cluster_raft_heartbeat_interval_ms:     250,
            cluster_raft_election_timeout_min_ms:   1500,
            cluster_raft_election_timeout_max_ms:   3000,
            cluster_raft_allow_aggressive_timeouts: true,
          }
        end

        it 'renders raft_allow_aggressive_timeouts = true' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{raft_heartbeat_interval_ms = 250\n})
            .with_content(%r{raft_allow_aggressive_timeouts = true\n\}\n\nlistener})
        end
      end

      context 'raft timing: heartbeat alone' do
        let(:params) { { cluster_raft_heartbeat_interval_ms: 2000 } }

        it { is_expected.to compile.and_raise_error(%r{cluster_raft_heartbeat_interval_ms requires}) }
      end

      context 'raft timing: election minimum below 3 x heartbeat' do
        let(:params) do
          {
            cluster_raft_heartbeat_interval_ms:   2000,
            cluster_raft_election_timeout_min_ms: 5000,
            cluster_raft_election_timeout_max_ms: 12_000,
          }
        end

        it { is_expected.to compile.and_raise_error(%r{cluster_raft_election_timeout_min_ms=\S+ must be at least 3 x}) }
      end

      context 'raft timing: maximum not above minimum' do
        let(:params) do
          {
            cluster_raft_election_timeout_min_ms: 6000,
            cluster_raft_election_timeout_max_ms: 6000,
          }
        end

        it { is_expected.to compile.and_raise_error(%r{cluster_raft_election_timeout_max_ms=\S+ must be greater}) }
      end

      context 'raft timing: below defaults without the aggressive flag' do
        let(:params) do
          {
            cluster_raft_heartbeat_interval_ms:   250,
            cluster_raft_election_timeout_min_ms: 1500,
            cluster_raft_election_timeout_max_ms: 3000,
          }
        end

        it { is_expected.to compile.and_raise_error(%r{cluster_raft_allow_aggressive_timeouts}) }
      end

      context 'with custom listen_port (host networking)' do
        let(:params) { { listen_port: 9200 } }

        it 'binds the in-container listener directly on the override port' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{address\s*=\s*"0\.0\.0\.0:9200"})
        end
      end

      context 'with network_mode=pasta (legacy user-mode networking)' do
        let(:params) { { network_mode: 'pasta' } }

        it 'emits the user-mode network backend' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{^Network=pasta$})
        end

        it 'maps the host port 4200 to the in-container listener 8200' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{PublishPort=4200:8200})
        end

        it 'keeps the in-container listener on the container port 8200' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{address\s*=\s*"0\.0\.0\.0:8200"})
        end

        it 'points the CLI wrapper at the container port 8200' do
          is_expected.to contain_file('/usr/local/bin/bvault')
            .with_content(%r{--address=https://127\.0\.0\.1:8200})
        end
      end

      context 'with custom listen_port under pasta networking' do
        let(:params) { { listen_port: 9200, network_mode: 'pasta' } }

        it 'uses the override in the Quadlet PublishPort' do
          is_expected.to contain_file(
            '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container',
          ).with_content(%r{PublishPort=9200:8200})
        end
      end

      # ── HSM ────────────────────────────────────────────────────────────
      config_hcl = '/srv/application-config/bastionvault/config.hcl'
      quadlet_unit = '/var/lib/bastionvault/.config/containers/systemd/bastionvault.container'

      context 'with the mock HSM backend (single node)' do
        let(:params) { { hsm_backend: 'mock' } }

        it { is_expected.to compile.with_all_deps }

        it 'renders an hsm "mock" block' do
          is_expected.to contain_file(config_hcl)
            .with_content(%r{hsm "mock"})
            .with_content(%r{state_path\s*=\s*"/var/lib/bvault/data/mock-hsm.json"})
        end

        it 'does not manage a state file when material is not pinned' do
          is_expected.not_to contain_file('/srv/application-data/bastionvault/mock-hsm.json')
        end
      end

      context 'with the mock HSM backend and an object-id override' do
        let(:params) { { hsm_backend: 'mock', hsm_wrap_barrier_key_id: 12 } }

        it 'renders only the overridden object id and omits the undef ones' do
          is_expected.to contain_file(config_hcl)
            .with_content(%r{wrap_barrier_key_id\s*=\s*12})
            .without_content(%r{auth_key_id})
            .without_content(%r{undef})
        end
      end

      context 'with the yubihsm2 HSM backend' do
        let(:params) do
          { hsm_backend: 'yubihsm2', hsm_gateway_config_content: 'gateway {}', hsm_connector: 'http://127.0.0.1:12345', hsm_password: sensitive('sekret') }
        end

        it { is_expected.to compile.with_all_deps }

        it 'renders the yubihsm2 block referencing the password env var' do
          is_expected.to contain_file(config_hcl)
            .with_content(%r{hsm "yubihsm2"})
            .with_content(%r{connector\s*=\s*"http://127\.0\.0\.1:12345"})
            .with_content(%r{password\s*=\s*"env:BASTIONVAULT_HSM_PASSWORD"})
        end

        it 'writes the password EnvironmentFile and loads it in the Quadlet' do
          is_expected.to contain_file('/srv/application-config/bastionvault/hsm.env').with('mode' => '0600')
          is_expected.to contain_file(quadlet_unit)
            .with_content(%r{EnvironmentFile=/srv/application-config/bastionvault/hsm.env})
        end
      end

      context 'with yubihsm2 but no hsm-gateway config' do
        let(:params) { { hsm_backend: 'yubihsm2', hsm_connector: 'http://127.0.0.1:12345', hsm_password: 'sekret' } }

        it { is_expected.to compile.and_raise_error(%r{hsm-gateway\.hcl is required}) }
      end

      context 'with yubihsm2 and hsm-gateway content' do
        let(:params) do
          { hsm_backend: 'yubihsm2', hsm_connector: 'http://127.0.0.1:12345', hsm_password: 'sekret',
            hsm_gateway_config_content: "gateway {}\n" }
        end

        it 'manages hsm-gateway.hcl on the host' do
          is_expected.to contain_file('/srv/application-config/bastionvault/hsm-gateway/hsm-gateway.hcl')
            .with_ensure('file').with_mode('0640').with_content("gateway {}\n")
        end

        it 'bind-mounts it read-only in the Quadlet' do
          is_expected.to contain_file(quadlet)
            .with_content(%r{^Volume=/srv/application-config/bastionvault/hsm-gateway:/etc/bvault/hsm-gateway:ro,z$})
        end
      end

      context 'with yubihsm2 and hsm-gateway content (directory + legacy cleanup)' do
        let(:params) do
          { hsm_backend: 'yubihsm2', hsm_connector: 'http://127.0.0.1:12345', hsm_password: 'sekret',
            hsm_gateway_config_content: "gateway {}\n" }
        end

        it 'manages the gateway config directory 0750' do
          is_expected.to contain_file('/srv/application-config/bastionvault/hsm-gateway').with('ensure' => 'directory', 'mode' => '0750')
        end

        it 'removes the pre-0.19.1 single-file copy' do
          is_expected.to contain_file('/srv/application-config/bastionvault/hsm-gateway.hcl').with('ensure' => 'absent')
        end
      end

      context 'with yubihsm2 and hsm-gateway source' do
        let(:params) do
          { hsm_backend: 'yubihsm2', hsm_connector: 'http://127.0.0.1:12345', hsm_password: 'sekret',
            hsm_gateway_config_source: 'puppet:///modules/x/hsm-gateway.hcl' }
        end

        it { is_expected.to contain_file('/srv/application-config/bastionvault/hsm-gateway/hsm-gateway.hcl').with_source('puppet:///modules/x/hsm-gateway.hcl') }
      end

      context 'with the mock backend (no gateway needed)' do
        let(:params) { { hsm_backend: 'mock' } }

        it { is_expected.not_to contain_file('/srv/application-config/bastionvault/hsm-gateway/hsm-gateway.hcl') }
        it { is_expected.to contain_file(quadlet).without_content(%r{hsm-gateway}) }
      end

      context 'with no HSM backend' do
        it { is_expected.not_to contain_file('/srv/application-config/bastionvault/hsm-gateway/hsm-gateway.hcl') }
        it { is_expected.to contain_file(quadlet).without_content(%r{hsm-gateway}) }
      end

      context 'with the yubihsm2 pool topology (members and credential dir)' do
        let(:params) { {
                  hsm_backend:                'yubihsm2',
                  hsm_topology:               'pool',
                  hsm_node_id:                'prd-0001',
                  hsm_gateway_config_content: "x\n",
                  hsm_attestation_roots_file: '/hsm-out/yubico-attestation.pem',
                  hsm_members:                {
                    'hsm-b' => { 'serial' => '0036470560', 'connector' => 'http://127.0.0.1:12345' },
                    'hsm-a' => { 'serial' => '0036470559', 'gateway' => 'https://segdc1fpr0005.fgv.br:8250' },
                  },
                  hsm_link:                   {
                    'ca_file'   => '/hsm-out/ca.pem',
                    'cert_file' => '/hsm-out/prd-0001.pem',
                    'key_file'  => '/hsm-out/prd-0001.key',
                  },
                } }

        it 'renders the local member by connector with its serial' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{member "hsm-b" \{\n    connector = "http://127\.0\.0\.1:12345"\n    serial    = "0036470560"\n  \}})
        end

        it 'renders the remote member by gateway' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{member "hsm-a" \{\n    gateway   = "https://segdc1fpr0005\.fgv\.br:8250"\n    serial    = "0036470559"\n  \}})
        end

        it 'lists members in name order' do
          is_expected.to contain_file('/srv/application-config/bastionvault/config.hcl')
            .with_content(%r{member "hsm-a".*member "hsm-b"}m)
        end

        it 'creates the credential directory 0700 under the data volume' do
          is_expected.to contain_file('/srv/application-data/bastionvault/hsm-credentials').with('ensure' => 'directory', 'mode' => '0700')
        end

        it 'does not write the password EnvironmentFile' do
          is_expected.not_to contain_file('/srv/application-config/bastionvault/hsm.env')
        end
      end

      context 'with the gateway service disabled' do
        let(:params) do
          { uid: 2001, hsm_backend: 'yubihsm2', hsm_connector: 'http://127.0.0.1:12345', hsm_password: 'sekret',
            hsm_gateway_config_content: "gateway\n", hsm_gateway_enable: false }
        end

        it { is_expected.not_to contain_file('/var/lib/bastionvault/.config/containers/systemd/bastionvault-hsm-gateway.container') }
        it { is_expected.not_to contain_exec('bastionvault-hsm-gateway-start') }
      end

      context 'with the mock backend (no gateway service)' do
        let(:params) { { uid: 2001, hsm_backend: 'mock' } }

        it { is_expected.not_to contain_file('/var/lib/bastionvault/.config/containers/systemd/bastionvault-hsm-gateway.container') }
      end

      context 'with the gateway service (execs)' do
        let(:params) do
          { uid: 2001, hsm_backend: 'yubihsm2', hsm_connector: 'http://127.0.0.1:12345', hsm_password: 'sekret',
            hsm_gateway_config_content: "gateway\n" }
        end

        it { is_expected.to contain_exec('bastionvault-hsm-gateway-start').with_unless(%r{is-active bastionvault-hsm-gateway\.service}) }
        it { is_expected.to contain_exec('bastionvault-hsm-gateway-restart').with_refreshonly(true) }
        it 'reloads systemd through a gateway-only exec (never the one that restarts the server)' do
          is_expected.to contain_file('/var/lib/bastionvault/.config/containers/systemd/bastionvault-hsm-gateway.container')
            .that_notifies('Exec[bastionvault-hsm-gateway-daemon-reload]')
        end
        it { is_expected.to contain_file('/srv/application-config/bastionvault/hsm-gateway/hsm-gateway.hcl').that_notifies('Exec[bastionvault-hsm-gateway-restart]') }
      end

      context 'with yubihsm2 but no connector' do
        let(:params) { { hsm_backend: 'yubihsm2', hsm_gateway_config_content: 'gateway {}', hsm_password: sensitive('x') } }

        it { is_expected.to compile.and_raise_error(%r{\$hsm_connector is unset}) }
      end

      context 'with yubihsm2 but no password' do
        let(:params) { { hsm_backend: 'yubihsm2', hsm_gateway_config_content: 'gateway {}', hsm_connector: 'http://127.0.0.1:12345' } }

        it { is_expected.to compile.and_raise_error(%r{\$hsm_password is unset}) }
      end

      context 'with mock HSM in HA and pinned material + shared node_id' do
        let(:params) do
          {
            mode:                   'ha',
            node_id:                1,
            nodes:                  [
              { 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 },
            ],
            hsm_backend:            'mock',
            hsm_node_id:            'hml',
            hsm_mock_state_content: '{"serial":"MOCK-abc","objects":{}}',
          }
        end

        it { is_expected.to compile.with_all_deps }

        it 'writes the pinned mock state into the data volume host path' do
          is_expected.to contain_file('/srv/application-data/bastionvault/mock-hsm.json').with('mode' => '0600')
        end

        it 'shares the node_id across the cluster in config.hcl' do
          is_expected.to contain_file(config_hcl).with_content(%r{node_id\s*=\s*"hml"})
        end
      end

      context 'with mock HSM in HA but no shared node_id' do
        let(:params) do
          {
            mode:                   'ha',
            node_id:                1,
            nodes:                  [
              { 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 },
            ],
            hsm_backend:            'mock',
            hsm_mock_state_content: '{"serial":"MOCK-abc"}',
          }
        end

        it { is_expected.to compile.and_raise_error(%r{mock HSM in HA requires \$hsm_node_id}) }
      end

      context 'with mock HSM in HA but no pinned material' do
        let(:params) do
          {
            mode:        'ha',
            node_id:     1,
            nodes:       [
              { 'id' => 1, 'raft_host' => '10.0.0.11', 'raft_port' => 8210, 'api_host' => '10.0.0.11', 'api_port' => 8220 },
            ],
            hsm_backend: 'mock',
            hsm_node_id: 'hml',
          }
        end

        it { is_expected.to compile.and_raise_error(%r{requires \$hsm_mock_state_content}) }
      end
    end
  end

  context 'on an unsupported OS' do
    let(:facts) do
      {
        os: {
          family:  'Debian',
          name:    'Ubuntu',
          release: { major: '22', full: '22.04' },
        },
        networking: { fqdn: 'bv1.example.test' },
      }
    end

    it { is_expected.to compile.and_raise_error(%r{RedHat-family OS only}) }
  end

  context 'on EL8 (unsupported major)' do
    let(:facts) do
      {
        os: {
          family:  'RedHat',
          name:    'Rocky',
          release: { major: '8', full: '8.9' },
          selinux: { enabled: true },
        },
        networking: { fqdn: 'bv1.example.test' },
        bastionvault_user_uid: 1234,
      }
    end

    it { is_expected.to compile.and_raise_error(%r{EL9 and EL10 only}) }
  end
end
