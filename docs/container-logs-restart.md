# Container logs & restart

Set **SSH target** in the host editor (`host`, `user@host`, or an alias from `~/.ssh/config`). The app runs your system `/usr/bin/ssh` non-interactively (`BatchMode`, 8 second connect timeout), so keys, `ProxyCommand` and `known_hosts` come from your own setup and the app stores no credentials. The remote user needs access to the Docker socket. Built-in targets are `heimdal` (an alias), `pi@100.117.132.92` (Controller), `pi@100.75.249.92` (Pi-hole), and `shadowwalker@100.105.155.121` (Huginn). Existing saved Heimdal, Controller and Pi-hole profiles receive theirs once, unless you already set one. Leave the field blank to keep a host read-only.

Connections are shared: the first ssh call to a host opens a connection (OpenSSH ControlMaster) and later calls reuse it for 120 seconds after their last use, so polling skips the handshake. On a LAN a reused call took about 0.05 seconds against 0.3 seconds cold; over a slower link the saving is larger. Control sockets live in `~/.ssh/homelab-dashboard`, which is created private to you (`0700`). If that directory cannot be made safe (a symlink, owned by someone else, or a path too long for a unix socket) the app silently opens a fresh connection each time. A reused connection keeps the route it was opened on, so after you change networks the next call may fail once, until ssh notices the dead link (about 45 seconds) and the app reconnects. Turn sharing off with `defaults write space.opsio.heimdal-dashboard shareSSHConnections -bool NO`.

## Recommended `~/.ssh/config`

Giving each host an alias keeps its address in one place and lets you set the SSH target to the alias instead of `user@ip`. The Heimdal entry is the existing LAN-first route with a Tailscale fallback.

```
Host heimdal
    User heimdal
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
    ServerAliveInterval 60
    ServerAliveCountMax 3
    ProxyCommand bash -c 'nc -z -w2 10.0.0.211 22 2>/dev/null && exec nc 10.0.0.211 22 || exec nc 100.110.136.4 22'

Host controller
    HostName 100.117.132.92
    User pi
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
    ServerAliveInterval 60
    ServerAliveCountMax 3

Host pi-hole
    HostName 100.75.249.92
    User pi
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
    ServerAliveInterval 60
    ServerAliveCountMax 3

Host *
    HashKnownHosts yes
```

- `IdentitiesOnly yes` stops ssh from offering every key in the agent first, which servers count against a small attempt limit ("Too many authentication failures"). It still uses `~/.ssh/id_rsa`.
- `HashKnownHosts yes` stores new `known_hosts` entries hashed, so the file no longer lists your hostnames in plain text. `ssh-keygen -F <host>` still finds them.
- A key with no passphrase is what makes the app's non-interactive mode work today. If you add a passphrase, also set `AddKeysToAgent yes` and `UseKeychain yes`, or the app will report that the key was rejected.
- Choose a `Host` pattern with care: the first matching block wins for each option, so keep specific hosts above `Host *`.

The host key must already be trusted. If it is not, the app reports it instead of connecting: run `ssh <target>` once in Terminal, check the fingerprint, and retry. Container names and SSH targets are validated before they reach a command line (a target cannot start with `-`; a name must match Docker's own alphabet). Remote Docker 20.10 and newer are supported.
