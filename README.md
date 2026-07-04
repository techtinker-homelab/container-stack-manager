# Container Stack Manager (CSM)

A unified CLI tool for managing Docker or Podman Compose stacks on a single host. CSM standardizes how you organize, create, and interact with your containerized applications, keeping your homelab or cloud server clean and easily managed.

---

**WARNING**: This project works but probably contains bugs. Please make sure you back up any container configs before you use this script at your own risk. Please see the [Disclaimer](##Disclaimer) below.

```

## Features

- **Unified syntax**: Wraps standard `docker compose` / `podman compose` commands into short, memorable syntax (`csm up`, `csm down`, `csm logs`).
- **Auto Scope Detection**: Automatically detects whether a stack should run as Docker Swarm or local compose. Falls back to marker files (`.swarm` / `.local`) when needed.
- **Standardized Structure**: Forces all container stacks into a single root directory (`/srv/stacks` by default) with isolated `.env` and `appdata/` directories.
- **Automated Setup**: The installer detects your container runtime, creates directories, sets permissions, and symlinks convenience paths.
- **Built-in Backups**: Easily snapshot a stack and its configuration to a centralized `.backups` directory.
- **Shell Aliases**: Source helper functions (`cds`, `hostip`, `lanip`, `vpnip`) in your shell rc for quick access.

---

- If you like this project and want to support me, here's a link:

<a href="https://ko-fi.com/drauku"><img src="https://ko-fi.com/img/githubbutton_sm.svg"></a>

---

## Installation Guide

**Prerequisites:** A Linux host (Debian, Ubuntu, Fedora, or Arch). You do not need a container runtime pre-installed; the installer can also handle this.

| Requirement | System install | Local install (`-l`) |
|---|---|---|
| bash ≥ 4.2 | required | required |
| sudo or root | not needed | required |

Docker or Podman will be detected automatically, or you can choose which to install during setup.

### Install modes

| Mode | Flag | Stacks directory | Binary location | Requires sudo |
|---|---|---|---|---|
| Local (default) | _(none)_ | `$HOME/stacks` | `~/.local/bin/csm` | no |
| System | `-s` / `--system` | `/srv/stacks` | `/usr/local/bin/csm` | yes |

### Step-by-step

1. **Clone the repository:**
   ```bash
   mkdir -p ~/git
   git clone https://gitlab.com/techtinker/container-stack-manager.git ~/git/container-stack-manager
   cd ~/git/container-stack-manager
   ```

2. **Ensure the installer is executable:**
   ```bash
   chmod +x install-csm.sh
   ```

3. **(Optional) Customize the installation:**
   You can change defaults before running the installer:
   ```bash
   export CSM_DIR=/opt/docker    # default: /srv/stacks (system) or $HOME/stacks (local)
   export CSM_GID=987            # default: 2000 (system install only)
   export CSM_UID=1005           # default: current user
   ```

4. **Run the installer:**

   **Local install** (default — installs to `$HOME/stacks`, no sudo required):
   ```bash
   ./install-csm.sh
   ```

   **System install** (installs to `/srv/stacks`, requires sudo):
   ```bash
   sudo ./install-csm.sh --system
   ```

   Use `-f` to skip confirmation prompts:
   ```bash
   ./install-csm.sh -f             # force local install
   sudo ./install-csm.sh -fs       # force system install
   ```

5. **The installer will:**
   1. Detect or offer to install Podman, Docker Local, or Docker Swarm
   2. Check / start the container service
   3. _(System only)_ Create a runtime group (`docker` or `podman`) at GID 2000 (if absent) and add your user to it
   4. Build the directory structure under `CSM_DIR`
   5. Copy core files (`csm.sh`) and set permissions
   6. _(System only)_ Create the `~/stacks` convenience symlink to `/srv/stacks`
   7. Symlink `csm` into `/usr/local/bin` (system) or `~/.local/bin` (local)

### Post-Installation

- _(System install)_ **NOTE:** If you were added to the runtime group, **log out and log back in** so group membership takes effect before using `csm`.
- _(Local install)_ Ensure `~/.local/bin` is in your `PATH` (the installer will remind you):
  ```bash
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc  # or ~/.zshrc
  ```
- Access your stacks at `~/stacks` (local install) or the `~/stacks` symlink (system install).
- Customize your setup by editing `user.conf`:
  ```bash
  csm config edit
  ```

---

## File Layout

### Repository (Pre-install)
```
./<repo>/
├── csm.sh              ← Main runtime script, symlinked to /usr/local/bin/csm
├── install-csm.sh      ← One-shot installer (run once; sets up the environment)
├── local.env           ← Example environment template
├── local.yml           ← Example compose config file
├── README.md           ← This file
├── swarm.env           ← Example environment template
└── swarm.yml           ← Example compose config file
```

### Installed Environment (Post-install)
By default (system install), CSM installs everything to `/srv/stacks` (accessible via `~/stacks` symlink). With `--local`, the root is `$HOME/stacks` directly.

```
/srv/stacks/        (system)  or  $HOME/stacks/  (local)   ← CSM root directory (CSM_DIR)
├── .backups/                    ← Automated stack backups
│   └── <stack>/                 - Individual stack backups subfolder
│       └── <stack>-YYYYMMDD_HHMMSS.tar.gz
├── .configs/                    ← Shared resources and tools
│   ├── csm.sh                   ← Main CSM script
│   ├── local.env                ← Environment variables for local scoped containers
│   ├── local.yml                ← Compose template for local/Podman
│   ├── swarm.env                ← Environment variables for swarm scoped containers
│   ├── swarm.yml                ← Compose template for swarm scoped containers
│   └── user.conf                ← User configuration values
├── .secrets/                    ← Secrets and environment variable templates
│   └── <variable_name>.secret   ← Secret file per secret variable
├── <stackname>/                 ← Individual stack directories
│   ├── .env                     ← Stack-specific environment variables
│   ├── .local or .swarm         ← Scope marker file
│   ├── appdata/                 ← Container config and data directories
│   ├── certs/                   ← Certificate files if used by the container (conditional)
│   └── compose.yml              ← Stack containers configuration
└── .templates/                  ← Pre-configured stack templates (feature still in development)
```

---

## Quick Start

Once installed, the `csm` command is available system-wide.

### Create a new stack
Creates the folder structure and skeleton files for a container stack
```bash
csm create my_stack
```

### Edit the Compose file
Opens the newly created `compose.yml` in your default `$EDITOR`.
```bash
csm edit my_stack
```

### Start the stack
```bash
csm up my_stack
```

### List stacks
```bash
csm ls                  # Lists all folders insice CSM_DIR and current state
```

### Check status
```bash
csm ps                  # Shows all containers across all stacks
csm status my_stack     # Shows status for a specific stack
```

### View logs
```bash
csm logs my_stack
```

---

## Command Reference

Run `csm --help` at any time to see the full list of commands.

```
csm <command> [<stack-name>] [options]
```

### Stack Lifecycle

| Command | Aliases | Description |
|---|---|---|
| `create <stack>` | `c` | Scaffold a new stack directory + compose file |
| `new <stack>` | `n` | Alias for `create` |
| `edit <stack>` | `e` | Open `compose.yml` in `$EDITOR` |
| `rename <old> <new>` | `r` | Rename a stack directory |
| `remove <stack>` | `rm` | Stop and remove containers (prompts) |
| `delete <stack>` | `dt` | Permanently delete stack + all data (prompts) |
| `backup <stack>` | `bu` | Archive stack to `.backups/` as tar.gz |
| `recreate <stack>` | `rc` | Delete and recreate stack from scratch (prompts) |
| `purge [stack...]` | `xx` | Purge one or all stacks — **WARNING: FINAL** |

### Stack Operations

| Command | Aliases | Description |
|---|---|---|
| `up <stack>` | `u` | Deploy stack (`compose up -d --remove-orphans`) |
| `down <stack>` | `d`, `dn` | Stop and remove containers (`compose down`) |
| `bounce <stack>` | `b` | Bring stack down then back up |
| `start <stack>` | `st` | Start stopped containers |
| `stop <stack>` | `sp` | Stop containers without removing |
| `restart <stack>` | `rs` | Restart containers |
| `update <stack>` | `ud` | Pull latest images then redeploy |

### Information

| Command | Aliases | Description |
|---|---|---|
| `ls` | `list`, `l` | List all stacks with running state and scope |
| `ps` | | List all containers (formatted, colorized) |
| `status <stack>` | `ps`, `s` | Show container/service status |
| `verify <stack>` | `v` | Validate `compose.yml` syntax |
| `inspect <stack>` | `i` | Inspect stack configuration |
| `logs <stack> [n]` | `g` | Follow logs (default: last 50 lines) |
| `net <action>` | | Network info: `host`, `inspect [name]`, `list` |
| `template` | `t` | Template management (not yet implemented) |

### Configuration

| Command | Aliases | Description |
|---|---|---|
| `config show` | `cfg show` | Print active config values |
| `config edit` | `cfg edit` | Open `user.conf` in `$EDITOR` |
| `config reload` | `cfg reload` | Re-source config files |

### Secrets Management

| Command | Aliases | Description |
|---|---|---|
| `secret <name>` |  | Create a Docker secret (swarm required) |
| `secret create <name>` | new | Explicit form of create |
| `secret ls` | list | List all Docker secrets |
| `secret rm <name>` | remove | Remove a Docker secret and its backup file |

Secrets are stored in `CSM_DIR/.secrets/` as `<name>.secret` files with `600` permissions.
When creating a secret, CSM will (in order of precedence):
1. Use an existing `.secret` file if present
2. Read from stdin if piped
3. Prompt for input interactively (hidden)

### Maintenance

| Command | Aliases | Description |
|---|---|---|
| `fix-perms [stack]` | `fp` | Repair permissions on `CSM_DIR` or a single stack |

Applies the correct permission model recursively:

| Path | Mode | Notes |
|---|---|---|
| Standard directories | `2770` + setgid | New files inherit group ownership |
| Config/data files | `660` | Group read/write |
| Shell scripts (`*.sh`) | `770` | Group-executable |
| `.secrets/` directory | `700` | Owner-only |
| `.secrets/*` files | `600` | Owner-only |
| `certs/` directories | `700` | TLS private keys must be owner-only |
| `certs/*` files | `600` | Owner-only |
| `appdata/` | **untouched** | Container-managed; `chmod` here breaks running services |

Run with `sudo` to also correct ownership (`csm_uid:csm_gid`). Supports `--dry-run`.

### Options

| Flag | Description |
|---|---|
| `-h`, `--help` | Show help text |
| `-v`, `--version` | Show version |
| `-a`, `--aliases` | Print shell aliases to eval in your shell rc |
| `--upgrade` | Re-run the installer to upgrade csm (requires sudo for system installs) |

---

## Shell Aliases

Some helpful shell aliases:

| Alias | Description |
|---|---|
| `cds [stack]` | cd into CSM root directory or a stackname dir (`$CSM_DIR`) |
| `iphost` | Show host public IP |
| `iplan <container>` | Show container IP via ipinfo.io |
| `ipvpn <container>` | Show container IP + host IP side-by-side |
| `genkey [number]` | Generates random value using "openssl rand -hex ## (32 is default) |
| `wtup <container>` | Updates container using nicholas-fedor's Watchtower fork. |

```bash
eval "$(csm --aliases)"
```

  Suggestion: add the above line to your `.bashrc`/`.zshrc` or `.profile` so these aliases are loaded in each terminal session.

---

## Scope Detection

CSM automatically determines whether a stack runs as **Docker Swarm** or **local compose** (Docker Compose / Podman Compose):

1. **Podman** → always local
2. **Marker files** → `.swarm` or `.local` in stack directory (explicit override)
3. **Swarm inactive** → local
4. **Swarm active + stack deployed** → swarm
5. **Fallback** → local

Manually add `.swarm` or `.local` marker files to force a specific scope when needed.

---

## Configuration

Configuration values are loaded in this order (later sources override earlier):

1. **Defaults** — Built-in default values
2. **`user.conf`** — User configuration (created during install)
3. **Environment variables** — `CSM_*` prefix takes highest precedence

Edit with `csm config edit` or manually edit `CSM_DIR/.configs/user.conf`.

### Configuration Variables

| Variable | Default Value | Description |
|---|---|---|
| `CSM_VERSION` | (set by installer) | CSM version |
| `CSM_RUNTIME` | (auto-detect) | `docker` or `podman` |
| `CSM_DIR` | `/srv/stacks` | Base install directory |
| `CSM_GID` | 2000 | GID for stack directory ownership |
| `CSM_UID` | (current user) | UID for stack directory ownership |
| `CSM_BACKUPS` | `${CSM_DIR}/.backups` | Backup archive location |
| `CSM_CONFIGS` | `${CSM_DIR}/.configs` | Config files location |
| `CSM_SECRETS` | `${CSM_DIR}/.secrets` | Secrets backup location |
| `CSM_TEMPLATES` | `${CSM_DIR}/.templates` | Templates location |
| `CSM_NET_EXTERNAL` | `external_edge` | Edge/ingress-facing network (created at install) |
| `CSM_NET_INTERNAL` | `internal_only` | Internal-only network for swarm stacks (created at install) |
| `CSM_NET_CIDR` | `172.20.0.0/16` | Network subnet |
| `CSM_VOLUME_SCOPE` | `local` | Volume scope |
| `CSM_VOLUME_LABEL` | `csm_volume` | Volume label |
| `CSM_BACKUP_MAX_AGE` | 30 | Backup retention (days) |
| `CSM_BACKUP_COMPRESSION` | `zip` | Backup compression format |
| `CSM_ENV_LOCAL` | `local.env` | Local environment file |
| `CSM_ENV_SWARM` | `swarm.env` | Swarm environment file |
| `CSM_YML_LOCAL` | `local.yml` | Local compose file |
| `CSM_YML_SWARM` | `swarm.yml` | Swarm compose file |

---

## Disclaimer

The idea for this project originated from @gkoerk's Docker setup for QTS. The scripting and recent rewrite are my own work, with assistance from LLMs for code review and bug finding.

Contributors have written this project to work as advertised to the best of their ability, but mistakes can and will happen. If you decide to use these scripts, you are expected to have done your own due diligence, read the scripts, and understood the code — you accept all responsibility and risk associated herein.

For questions or issues, I'm active in the following communities:
- [QNAP Unofficial Discord](https://discord.gg/NaxEB4sz7G)
- [Ugreen Official Discord](https://discord.gg/JQywpNUZU7)
- [Techtinker Matrix](https://matrix.to/#/!AESnmgfDCZGhIREtbb:matrix.org?via=matrix.org)

## License

Use of this project is governed by the BSD 3-Clause License – see [LICENSE](LICENSE) for details.
