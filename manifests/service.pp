# @summary Install the Quadlet unit and start the rootless service.
#
# @api private
class bastionvault::service {
  $user  = $bastionvault::user
  $group = $bastionvault::group
  $home  = "/var/lib/${user}"
  $unit_path = "${home}/.config/containers/systemd/bastionvault.container"

  # Resolve UID at apply time. Prefer the explicit param; otherwise fall back
  # to the custom fact populated after the user is created.
  $_uid_fact = $facts.dig('bastionvault_user_uid')
  $_uid = $bastionvault::uid ? {
    undef   => $_uid_fact,
    default => $bastionvault::uid,
  }

  if $_uid == undef {
    # First Puppet run: user just created, fact not yet populated.
    # Skip the user-systemd interactions; the next run will manage them.
    notice('bastionvault::service: UID not yet known (custom fact missing). Quadlet unit + service will be applied on the next run.')
  } else {
    # systemctl --user must be run as the user with XDG_RUNTIME_DIR pointing at
    # the lingering runtime dir. We deliberately do NOT use `sudo -i` because the
    # account's shell is /sbin/nologin, which would refuse the login.
    $runas = "/usr/bin/sudo -u ${user} /usr/bin/env XDG_RUNTIME_DIR=/run/user/${_uid}"

    # Apply subid changes to podman's storage. Required after writing
    # /etc/subuid and /etc/subgid for the first time, otherwise the rootless
    # user namespace is built with the old (empty) mapping and image pulls
    # fail with "potentially insufficient UIDs or GIDs available". Idempotent
    # via a flag file under the user's home.
    $_migrate_flag = "${home}/.podman-subid-migrated"
    exec { 'bastionvault-podman-migrate':
      command => "${runas} /bin/sh -c '/usr/bin/podman system migrate && /usr/bin/touch ${_migrate_flag}'",
      creates => $_migrate_flag,
      cwd     => $home,
      # The subuid/subgid files must be fully written before podman reads the
      # ranges into the user's container storage. baseapp::subid owns those
      # concat targets, so depend on the built files (Concat[...]) directly.
      require => [
        Concat['/etc/subuid'],
        Concat['/etc/subgid'],
      ],
    }

    # Registry credentials for the rootless pull. podman reads
    # ~/.config/containers/auth.json when no $XDG_RUNTIME_DIR auth file exists.
    # Written before the Quadlet so the first start/restart can already pull.
    if $bastionvault::registry_username != undef {
      $_reg_pw = $bastionvault::registry_password ? {
        Sensitive => $bastionvault::registry_password.unwrap,
        default   => $bastionvault::registry_password,
      }
      $_reg_auth = base64('encode', "${bastionvault::registry_username}:${_reg_pw}", 'strict')

      file { "${home}/.config/containers/auth.json":
        ensure  => file,
        owner   => $user,
        group   => $group,
        mode    => '0600',
        content => Sensitive("{\"auths\":{\"${bastionvault::registry}\":{\"auth\":\"${_reg_auth}\"}}}\n"),
        require => File["${home}/.config/containers"],
        before  => [Exec['bastionvault-user-restart'], Exec['bastionvault-user-start']],
      }
    }

    file { $unit_path:
      ensure  => file,
      owner   => $user,
      group   => $group,
      mode    => '0640',
      content => epp('bastionvault/bastionvault.container.epp', {
          'image_ref'                => $bastionvault::image_ref,
          'container_uid'            => $bastionvault::container_uid,
          'container_gid'            => $bastionvault::container_gid,
          'network_mode'             => $bastionvault::network_mode,
          'listen_port'              => $bastionvault::listen_port,
          'container_port'           => $bastionvault::container_port,
          'mode'                     => $bastionvault::mode,
          'raft_port'                => $bastionvault::raft_port,
          'internal_api_port'        => $bastionvault::internal_api_port,
          'config_dir'               => $bastionvault::config_dir,
          'tls_dir'                  => $bastionvault::tls_dir,
          'data_dir'                 => $bastionvault::data_dir,
          'log_dir'                  => $bastionvault::log_dir,
          'backup_dir'               => $bastionvault::backup_dir,
          'cli_token_dir'            => $bastionvault::cli_token_dir,
          'hsm_out_dir'              => $bastionvault::hsm_out_dir,
          'mount_host_ca_bundle'     => $bastionvault::mount_host_ca_bundle,
          'host_ca_bundle_effective' => $bastionvault::host_ca_bundle_effective,
          'log_level'                => $bastionvault::log_level,
          # Also export the process-plugin staging dir as BV_PLUGIN_RUNTIME_DIR
          # so the runtime honours it directly; undef omits the Environment line
          # and leaves the server on its OS-temp default (matching config.hcl).
          'plugin_runtime_dir'       => $bastionvault::plugin_runtime_dir,
          # Only load the password EnvironmentFile for the real HSM (the mock
          # needs no secret); undef omits the EnvironmentFile= line entirely.
          # The hsm-gateway config DIRECTORY is bind-mounted only for the yubihsm2 backend.
          'hsm_gateway_config_dir'   => $bastionvault::hsm_backend ? {
            'yubihsm2' => $bastionvault::hsm_gateway_config_dir,
            default    => undef,
          },
          'hsm_env_file'             => $bastionvault::hsm_topology ? {
            'pool'  => undef,
            default => $bastionvault::hsm_backend ? {
              'yubihsm2' => $bastionvault::hsm_env_file,
              default    => undef,
            },
          },
      }),
      notify  => Exec['bastionvault-user-daemon-reload'],
    }

    # Reload the user systemd manager so it picks up the Quadlet generator.
    exec { 'bastionvault-user-daemon-reload':
      command     => "${runas} /usr/bin/systemctl --user daemon-reload",
      cwd         => $home,
      refreshonly => true,
      notify      => Exec['bastionvault-user-restart'],
    }

    exec { 'bastionvault-user-restart':
      command     => "${runas} /usr/bin/systemctl --user restart bastionvault.service",
      cwd         => $home,
      refreshonly => true,
    }

    # A reissued self-signed certificate (tls_self_signed_reissue) is read by
    # the server only at start: restart the container so it serves the new
    # key. Declared only when the reissue exec exists; without the opt-in a
    # certificate change never restarts the service.
    if defined(Exec['bastionvault-self-signed-cert-reissue']) {
      Exec['bastionvault-self-signed-cert-reissue'] ~> Exec['bastionvault-user-restart']
    }

    # Quadlet-generated units cannot be `systemctl enable`d (they live under
    # /run/.../generator/). Auto-start at boot is configured via [Install] in
    # the .container file; here we only need to start it on first apply.
    exec { 'bastionvault-user-start':
      command => "${runas} /usr/bin/systemctl --user start bastionvault.service",
      unless  => "${runas} /usr/bin/systemctl --user is-active bastionvault.service",
      cwd     => $home,
      require => [
        File[$unit_path],
        Exec['bastionvault-user-daemon-reload'],
        Exec['bastionvault-podman-migrate'],
      ],
    }

    # HSM gateway: its own Quadlet so it stays up independently of the server
    # container (Restart=always, started at boot through the user's linger).
    if $bastionvault::hsm_gateway_service {
      $_gw_unit_path = "${home}/.config/containers/systemd/bastionvault-hsm-gateway.container"

      file { $_gw_unit_path:
        ensure  => file,
        owner   => $user,
        group   => $group,
        mode    => '0640',
        content => epp('bastionvault/bastionvault-hsm-gateway.container.epp', {
            'image_ref'              => $bastionvault::image_ref,
            'container_uid'          => $bastionvault::container_uid,
            'container_gid'          => $bastionvault::container_gid,
            'hsm_gateway_config_dir' => $bastionvault::hsm_gateway_config_dir,
            'hsm_out_dir'            => $bastionvault::hsm_out_dir,
            'log_level'              => $bastionvault::log_level,
        }),
        notify  => Exec['bastionvault-hsm-gateway-daemon-reload'],
      }

      # A dedicated reload: the server's `bastionvault-user-daemon-reload` is
      # chained to a restart of the SERVER container, which a gateway-only
      # change must never trigger.
      exec { 'bastionvault-hsm-gateway-daemon-reload':
        command     => "${runas} /usr/bin/systemctl --user daemon-reload",
        cwd         => $home,
        refreshonly => true,
      }

      exec { 'bastionvault-hsm-gateway-restart':
        command     => "${runas} /usr/bin/systemctl --user restart bastionvault-hsm-gateway.service",
        cwd         => $home,
        refreshonly => true,
      }

      exec { 'bastionvault-hsm-gateway-start':
        command => "${runas} /usr/bin/systemctl --user start bastionvault-hsm-gateway.service",
        unless  => "${runas} /usr/bin/systemctl --user is-active bastionvault-hsm-gateway.service",
        cwd     => $home,
        require => [
          File[$_gw_unit_path],
          File[$bastionvault::hsm_gateway_config],
          Exec['bastionvault-hsm-gateway-daemon-reload'],
          Exec['bastionvault-podman-migrate'],
        ],
      }

      # A unit change needs the reload first; config or certificate changes
      # restart the gateway (it reads them only at start).
      Exec['bastionvault-hsm-gateway-daemon-reload'] -> Exec['bastionvault-hsm-gateway-restart']
      File[$_gw_unit_path] ~> Exec['bastionvault-hsm-gateway-restart']
      File[$bastionvault::hsm_gateway_config] ~> Exec['bastionvault-hsm-gateway-restart']
      $bastionvault::hsm_link_files.each |$_n, $_s| {
        File["${bastionvault::hsm_out_dir}/${_n}"] ~> Exec['bastionvault-hsm-gateway-restart']
      }
    }

    # System-level wrapper unit so operators can run `systemctl status
    # bastionvault` (and start/stop/reload) without remembering the
    # `--user --machine=<user>@.host` incantation. The wrapper is a
    # oneshot/RemainAfterExit unit that proxies to the rootless user
    # service via systemd's user@.host machine target.
    file { '/etc/systemd/system/bastionvault.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('bastionvault/bastionvault.service.epp', { 'uid' => $_uid, 'user' => $user }),
      notify  => Exec['bastionvault-system-daemon-reload'],
    }

    exec { 'bastionvault-system-daemon-reload':
      command     => '/usr/bin/systemctl daemon-reload',
      refreshonly => true,
    }

    service { 'bastionvault':
      ensure  => running,
      enable  => true,
      require => [
        File['/etc/systemd/system/bastionvault.service'],
        Exec['bastionvault-system-daemon-reload'],
        Exec['bastionvault-user-start'],
      ],
    }
  }

  if $bastionvault::manage_firewall {
    notice("bastionvault::service: \$manage_firewall is true; ensure firewalld permits tcp/${bastionvault::listen_port}.")
  }
}
