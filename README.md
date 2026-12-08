# Container Stack Manager (CSM)

A unified CLI tool for managing Docker or Podman Compose stacks on a single host. CSM standardizes how you organize, create, and interact with your containerized applications, keeping your homelab or cloud server clean and easily managed.

---

**WARNING**: This project works but probably contains bugs. Please make sure you back up any container configs before you use this script at your own risk. Please see the [Disclaimer](#disclaimer) below.

## Features

- **Unified syntax**: Wraps standard `docker compose` / `podman compose` commands into short, memorable 2-letter commands (`csm cr`, `csm up`, `csm dn`), each with a matching `--long-form`.
- **Auto Scope Detection**: Automatically detects whether a stack should run as Docker Swarm or local compose. Falls back to marker files (`.swarm` / `.local`) when needed.
- **Standardized Structure**: Forces all container stacks into a single root directory (`$HOME/stacks` for a user install, `/srv/stacks` for a system install) with isolated `.env` and `appdata/` directories.
- **Automated Setup**: The installer detects your container runtime, creates directories, sets permissions, and symlinks convenience paths — see [INSTALL.md](INSTALL.md).
- **Built-in Backups**: Easily snapshot a stack (or all stacks) and its configuration to a centralized `.backups` directory.
- **Self-Update & Tier Migration**: Update in place (`csm -v u`) or move an existing install between user and system tiers (`csm --migrate <target>`) without reinstalling from scratch.
- **Shell Aliases**: Source helper functions (`cds`, `iphost`, `iplan`, `ipvpn`, `genkey`, `wtup`) in your shell rc for quick access.

---

- If you like this project and want to support me, here's a link:

<a href="https://ko-fi.com/drauku"><img src="https://ko-fi.com/img/githubbutton_sm.svg"></a>

---

## Installation

Full step-by-step instructions, installer flags, updating, tier migration, and uninstalling are in **[INSTALL.md](INSTALL.md)**. Quick version:

```bash
git clone https://gitlab.com/techtinker/container-stack-manager.git ~/git/container-stack-manager
cd ~/git/container-stack-manager
chmod +x install-csm.sh
./install-csm.sh              # user install: $HOME/stacks, no sudo
# sudo ./install-csm.sh --system   # or, system install: /srv/stacks
```

---

## File Layout

### Repository (Pre-install)
```
./<repo>/
├── csm.sh          ← Main runtime script, symlinked to ~/.local/bin/csm and sm (or /usr/local/bin)
├── install-csm.sh  ← One-shot installer (run once; sets up the environment)
├── local.env       ← Environment template for local (non-swarm) stacks
├── local.yml       ← Compose scaffold copied into every new local-scope stack
├── swarm.env       ← Environment template for swarm stacks
├── swarm.yml       ← Compose scaffold copied into every new swarm-scope stack
├── VERSION         ← Current CSM version
├── README.md       ← This file
├── INSTALL.md      ← Full installation/update/migration/uninstall guide
└── LICENSE         ← BSD 3-Clause License
```

`local.yml`/`swarm.yml` aren't just references — `csm create` copies whichever
one matches the target scope verbatim as the new stack's `compose.yml`
(currently a minimal `traefik/whoami` example). Every new stack starts from
that file, so review and edit it before deploying. The scaffolds read
`${var_domain}` from the stack's `.env` (set it in `local.env`/`swarm.env`),
and `swarm.yml` only starts tasks on nodes labelled `tier=worker`.

Edits to the copies in `.configs/` are kept when the installer runs again: a
shipped file that differs from yours is saved beside it as `<name>.new`.

### Installed Environment (Post-install)
By default (user install), CSM installs everything to `$HOME/stacks` directly. With `--system`, the root is `/srv/stacks` (accessible via `~/stacks` symlink).

```
$HOME/stacks/  (user)  or  /srv/stacks/        (system)   ← CSM root directory (CSM_DIR)
├── .backups/                    ← Automated stack backups + csm.sh backups from updates
│   └── <stack>/                 - Individual stack backups subfolder
│       └── <stack>_YYYYMMDD_HHMMSS.tar.gz
├── .configs/                    ← Shared resources and tools
│   ├── csm.sh                   ← Main CSM script
│   ├── local.env                ← Environment variables for local scoped containers
│   ├── local.yml                ← Compose scaffold for local/Podman stacks
│   ├── swarm.env                ← Environment variables for swarm scoped containers
│   ├── swarm.yml                ← Compose scaffold for Docker Swarm stacks
│   └── user.conf                ← User configuration values
├── .secrets/                    ← Secrets and environment variable templates
│   └── <variable_name>.secret   ← Secret file per secret variable
├── <stackname>/                 ← Individual stack directories
│   ├── .env                     ← Stack-specific environment variables
│   ├── .local or .swarm         ← Scope marker file
│   ├── appdata/                 ← Container config and data directories
│   ├── certs/                   ← Certificate files if used by the container (conditional)
│   └── compose.yml              ← Stack containers configuration
└── .templates/                  ← Locally cached app-stack templates (see `csm templates`)
```

---

## Quick Start

Once installed, the `csm` command is available system-wide. `sm` is a symlink to
the same script, usable anywhere `csm` is.

### Create a new stack
Creates the folder structure and skeleton `compose.yml` for a container stack (scaffolded from `local.yml`/`swarm.yml` — see [File Layout](#file-layout) above):
```bash
csm cr my_stack       # or: csm create my_stack / csm -c my_stack / csm --create my_stack
csm cr web api db     # several at once; all share one scope
csm cr my_stack --swarm   # force scope instead of auto-detecting
```

Scope is auto-detected (swarm when a Swarm ingress network exists, otherwise
local) and applies to every name in the run. It must be given as `--local` or
`--swarm`; a bare `local`/`swarm` is rejected rather than being read as a stack
name. Podman has no Swarm, so `--swarm` is refused when Podman is the runtime.

Stack names may contain letters, digits, `_`, `.` and `-`. Compose lowercases
the directory name and drops other characters to form its project name (`Web.App`
becomes `webapp`); CSM matches containers and volumes by that project name.

### Edit the Compose file
Opens the newly created `compose.yml` in your default `$EDITOR`:
```bash
csm ed my_stack        # or: csm edit my_stack / csm -e my_stack / csm --edit my_stack
```

### Start the stack
```bash
csm up my_stack        # or: csm -u my_stack / csm --up my_stack   (up is already a bare word)
```

### List stacks
```bash
csm ls                  # Lists all folders inside CSM_DIR and current state
```

### Check status
```bash
csm ps                  # Shows all containers across all stacks
csm ps my_stack         # Shows status for a specific stack
```

### View logs
```bash
csm lg my_stack         # or: csm logs my_stack / csm -g my_stack / csm --logs my_stack
```

---

## Command Reference

Run `csm --help` at any time to see the full, authoritative list of commands — the tables below mirror it. Every command accepts its 2-letter code, its bare long-form word, and its `--long-form` interchangeably (e.g. `cr`, `create`, and `--create` are the same command); short flags (where one exists) work too, but never combine with each other. A single bare letter with no dash (e.g. `c` instead of `-c`) is **not** recognized.

```
csm <command> [<stack-name>] [options]
```

### Stack Lifecycle

| Command | Flags | Description |
|---|---|---|
| `cr <stack>...` | `new`, `create`, `-c`, `--create` | Create stack directories + compose scaffolds; accepts several names at once, plus `--local`/`--swarm` to force scope |
| `ed <stack>` | `edit`, `-e`, `--edit` | Open `compose.yml` in `$EDITOR` |
| `rn <old> <new>` | `rename`, `-r`, `--rename` | Rename a stack directory. The stack must be stopped first (its containers are tied to the old name); existing backups stay under the old name |
| `rc <stack>` | `recreate`, `--recreate` | Delete and recreate stack from scratch (prompts) |
| `bu [stack]` | `backup`, `--backup` | Archive stack to `.backups/` as tar.gz; omit stack to back up **ALL** stacks (prompts) |
| `dt <stack>` | `delete`, `--delete` | Backup, remove containers, then permanently delete the stack directory and the data in it (prompts). Named volumes are kept; run `csm rm <stack>` first to remove those too |
| `rm <stack>` | `remove`, `--remove` | Remove containers + volumes only (like `docker rm`) — leaves `appdata/` and compose files on disk untouched; **no backup, no prompt** |
| `xx [stacks...]` | `purge`, `--purge` | Purge stacks + data without a backup (optionally nuke that stack's backups too); omit stacks to purge **ALL** (double confirms; never touches backups — delete those manually). Asks before removing any containers; named volumes are kept |

### Stack Operations

| Command | Flags | Description |
|---|---|---|
| `up <stack>` | `-u`, `--up` | Deploy stack (`up -d --remove-orphans`) |
| `dn <stack>` | `down`, `-d`, `--down` | Stop and remove containers (`down`) |
| `bn <stack>` | `bounce`, `-b`, `--bounce` | Bring stack down then back up |
| `st <stack>` | `start`, `--start` | Start stopped containers |
| `sp <stack>` | `stop`, `--stop` | Stop containers without removing them. Swarm has no stopped state, so on a Swarm stack this removes the stack's services, same as `dn` |
| `rs <stack>` | `restart`, `--restart` | Restart containers. On a Swarm stack every service is force-updated (a redeploy of an unchanged spec restarts nothing) |
| `ud <stack>` | `update`, `--update` | Pull latest images then redeploy |

Each of these commands takes exactly one stack name; extra names or unknown
options are rejected rather than ignored.

`up`, `bn`, and `ud` accept `-w`/`--wait` (and `rs` on Swarm, where it waits for the forced service updates). On Swarm these deploy with
`--detach=false`, so the command blocks until the services converge and reports
the real outcome instead of returning as soon as Swarm accepts the spec. Without
it they use `--detach=true`. (`docker stack deploy` has `--detach` from Docker
CLI 26; on older CLIs CSM leaves the flag out and `--wait` only warns.) On local
(compose) stacks the flag adds `--wait` to
`compose up`, which blocks until containers are running and healthchecks pass.
Either way a service that never becomes healthy will block until you interrupt
it, so prefer the default in scripts and cron.

### Information

| Command | Flags | Description |
|---|---|---|
| `in <stack>` | `inspect`, `-i`, `--inspect` | Inspect + validate stack config |
| `lg <stack> [n]` | `logs`, `-g`, `--logs` | Follow logs (default: last 50 lines) |
| `ls [flags]` | `list`, `-l`, `--list` | List all stacks (default: no ports); add `p`/`ports` to show ports, `no-unmanaged` to skip unmanaged-project detection |
| `ps [stack]` | `process`, `-p`, `--process` | Show status for `<stack>`; omit `<stack>` to list all running containers (flat). With no stack: add `-a`/`--all` for every container regardless of status (flat), or `-s`/`--stacks` for a per-stack Swarm breakdown (running only) |
| `tm [action]` | `template`, `templates`, `-t`, `--template` | Manage app-stack templates: `list` (default), `show <t>`, `fetch <t>`, `new <t> <stack> [--local\|--swarm]`, `update`, `rm <t>` — see [Templates](#templates) |
| `nt [action]` | `net`, `-n`, `--net` | Network info: `host` (host networking), `inspect <name>`, `list` (default), `create [name]` (create the configured CSM networks if missing, or just `<name>`; overlay on an active Swarm, bridge otherwise; the internal network is created with `--internal`) |

### Configuration

| Command | Flags | Description |
|---|---|---|
| `cg [action]` | `config`, `--config` | `show` (default) displays active config, `edit` opens `user.conf` in `$EDITOR`, `reload` re-sources config files |

### Secrets

| Command | Flags | Description |
|---|---|---|
| `sc [action]` | `secret`, `--secret` | `ls`/`list` all Docker secrets; `nw`/`new <name>` creates one; `rm`/`remove <name>` removes one + its backup file (all require Swarm active) |

Secrets are stored in `CSM_DIR/.secrets/` as `<name>.secret` files with `600` permissions. When creating a secret, CSM will (in order of precedence):
1. Use an existing `.secret` file if present
2. Read from stdin if piped
3. Prompt for input interactively (hidden)

Docker exposes a created secret to a container as a file under `/run/secrets/<name>` — CSM doesn't merge secrets with `.env` values in any way, so if a compose service defines both an `.env` value and a secret for the same purpose (e.g. a database password), the application itself must be written to prefer the mounted secret file.

### Maintenance

| Command | Flags | Description |
|---|---|---|
| `fp [stack]` | `fix-perms`, `--fix-perms` | Repair permissions on `CSM_DIR` or a single stack |
| `mg <system\|user>` | `migrate`, `-m`, `--migrate` | Move this install between user (`$HOME/stacks`) and system (`/srv/stacks`) tiers via `install-csm.sh --migrate` — stops affected stacks first; sudo required for the system side. See [INSTALL.md](INSTALL.md#migrating-between-tiers). |

`fix-perms` applies the correct permission model recursively:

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

Run with `sudo` to also correct ownership (`csm_uid:csm_gid`); because `sudo` usually cannot see `~/.local/bin`, a user install needs the script path: `sudo ~/stacks/.configs/csm.sh fp`. Supports `--dry-run`.

### Options

| Flag | Description |
|---|---|
| `help`, `-h`, `--help` | Show help text |
| `version`, `-v`, `--version` | Show version |
| `-v u`, `-v -u`, `--version update` | Re-run the installer to upgrade csm (sudo for system installs) — see [INSTALL.md](INSTALL.md#updating-csm) |
| `aliases`, `-a`, `--aliases` | Print shell aliases to eval in your shell rc |
| `info`, `--info` | Show CSM, runtime, and environment diagnostic info (versions, install tier, Swarm state, networks, host) |
| `--dry-run` | Show what would be done, for any command, without doing it. Passed on to the installer by `csm -v u` and `csm migrate` |
| `--force` | Skip confirmation prompts, for any command. Two prompts are always asked: purging with no stack names (purge **ALL**), and deleting a purged stack's backups |
| `--debug` | Show verbose step-by-step logging, for any command |

**Notes:** Every command accepts its 2-letter code, bare long-form word, and `--long-form` interchangeably (e.g. `cr`, `create`, and `--create` are all the same command). Single-letter short flags (`-b -c -d -e -g -i -l -m -n -p -r -s -t -u`) work too, but never combine with each other (each command does one thing at a time). `-v`/`-h`/`-a` are unrelated pre-existing flags and keep their current meaning. `--dry-run`/`--force`/`--debug` remain `--long-form`-only (no bare word, so a stack literally named "force" or "debug" is never mistaken for the modifier). A single bare letter with no dash (e.g. `c` instead of `-c`) is still not recognized.

---

## Shell Aliases

Some helpful shell aliases/functions:

| Alias | Description |
|---|---|
| `cds [stack]` | cd into CSM root directory or a stack's dir (`$CSM_DIR`) |
| `iphost` | Show host public IP |
| `iplan <container>` | Show container IP via ipinfo.io |
| `ipvpn <container>` | Show container IP + host IP side-by-side |
| `genkey [number]` | Generates a random value using `openssl rand -hex ##` (32 is default) |
| `wtup <container>` | Updates a single container using nicholas-fedor's Watchtower fork |

```bash
eval "$(csm --aliases)"
```

Suggestion: add the above line to your `.bashrc` or `.zshrc` so these aliases are loaded in each terminal session. The output is bash/zsh syntax, so it does not belong in `.profile`.

---

## Templates

`csm templates` (short form `csm tm`) pulls ready-made compose stacks from a remote repository so you
can scaffold a new stack from a known-good starting point instead of the bare
`traefik/whoami` example.

```bash
csm tm list                     # list templates from the manifest (default action)
csm tm show traefik             # print a template's compose.yml for review
csm tm fetch traefik            # (re)download it into the local cache (CSM_DIR/.templates/)
csm tm new traefik my_proxy     # create a new stack "my_proxy" from the "traefik" template
csm tm new traefik my_proxy --local   # force the scope instead of auto-detecting
csm tm update                   # refresh the manifest AND re-download every cached template
csm tm rm traefik               # remove a cached template
```

`new` fetches the template on demand if it isn't already cached, copies its
`compose.yml` (and its `.env`, or the scope's env scaffold when the template
ships none) into a fresh stack directory, substitutes
the `CSM_NETWORK_PLACEHOLDER` token with your edge network, drops the scope
marker, and applies the standard permissions — exactly like `csm create`, but
starting from the template instead of the built-in scaffold. **Always review a
fetched `compose.yml` before deploying it.**

### Where templates come from

The source repository is derived entirely from the `CSM_TEMPLATE_*` primitives
in `user.conf` (`CSM_TEMPLATE_SOURCE`, `CSM_TEMPLATE_BRANCH`,
`CSM_TEMPLATE_REPO_NAME`, and the per-forge `CSM_TEMPLATE_*_OWNER`) — CSM builds
the actual URLs in code, so no full URL is ever stored in (or sourced from) the
config. Fetches use HTTPS-only, TLS-pinned `curl` against the fixed
gitlab.com / codeberg.org / github forge hosts.

### Repository layout the manifest expects

```
<templates repo>/
├── manifest                    ← index, one template per line
├── traefik/
│   ├── compose.yml             ← required
│   ├── .env                    ← optional
│   └── README.md               ← optional
└── whoami/
    └── compose.yml
```

Each `manifest` line is `name[|scope[|description]]`; blank lines and `#`
comments are ignored. Template names are held to the same strict allowlist as
stack names (`^[A-Za-z0-9][A-Za-z0-9_.-]*$`), so a manifest entry that tries
path traversal or shell metacharacters is skipped rather than fetched.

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
2. **`user.conf`** — User configuration (created during install, in `CSM_DIR/.configs/`)
3. **An exported `CSM_*` environment variable** — wins over whatever `user.conf` has for that same key. `csm` uses it for the current invocation only; `install-csm.sh` also writes it back to `user.conf`

In practice: once `user.conf` exists (it always does after install), it's the
authoritative source for its keys unless you explicitly `export` an
overriding value before running `csm`/`install-csm.sh`. `csm.sh` also loads a
secondary, personal override file after the main one — `~/.config/csm/user.conf`
— useful for tweaking a value on a shared/system install without touching the
shared config (subject to the same env-var-wins rule above).

Edit the primary file with `csm config edit`, or manually edit `CSM_DIR/.configs/user.conf`.

### Configuration Variables

| Variable | Default Value | Description |
|---|---|---|
| `CSM_VERSION` | (set by installer) | CSM version |
| `CSM_REPO_PATH` | git checkout dir, or `${CSM_CONFIGS}/.source` | Where `csm -v u`/self-update fetches/pulls from |
| `CSM_SYSTEM_INSTALL` | `0` | `1` for a system install, `0` for user |
| `CSM_RUNTIME` | (recorded by the installer) | `docker` or `podman`. `csm` uses this runtime whenever its binary is installed. Blank means auto-detect: Podman with a working `podman compose` first, then Docker |
| `CSM_GID` | 2000 | GID for stack directory ownership |
| `CSM_UID` | (current user) | UID for stack directory ownership |
| `CSM_DIR` | `$HOME/stacks` (user) / `/srv/stacks` (system) | Base install directory |
| `CSM_BACKUPS` | `${CSM_DIR}/.backups` | Backup archive location |
| `CSM_CONFIGS` | `${CSM_DIR}/.configs` | Config files location |
| `CSM_SECRETS` | `${CSM_DIR}/.secrets` | Secrets backup location |
| `CSM_TEMPLATES` | `${CSM_DIR}/.templates` | Templates location |
| `CSM_NET_EXTERNAL` | `external_edge` | Edge/ingress-facing network (created at install; `csm net create` recreates it if missing) |
| `CSM_NET_INTERNAL` | `internal_only` | Internal network with no route to outside networks (created with `--internal` at install; `csm net create` recreates it if missing). A network created by an earlier version is left as it is; `csm info` shows whether it is internal |
| `CSM_NET_CIDR` | `172.20.0.0/16` | Reserved for future use — not yet applied to network creation |
| `CSM_VOLUME_LABEL` | `csm_volume` | Reserved for future use — not yet applied to volume creation |
| `CSM_BACKUP_MAX_AGE` | 30 | Backup retention in days (`0` = keep forever) |
| `CSM_BACKUP_COMPRESSION` | `zip` | Reserved for future use — backups are always `tar.gz` |
| `CSM_ENV_LOCAL` | `local.env` | File in `CSM_CONFIGS` copied as the `.env` of new local stacks |
| `CSM_ENV_SWARM` | `swarm.env` | File in `CSM_CONFIGS` copied as the `.env` of new swarm stacks |
| `CSM_YML_LOCAL` | `local.yml` | File in `CSM_CONFIGS` copied as the `compose.yml` of new local stacks |
| `CSM_YML_SWARM` | `swarm.yml` | File in `CSM_CONFIGS` copied as the `compose.yml` of new swarm stacks |
| `CSM_CONF_FILE` | `user.conf` | Fixed: `csm` always reads `user.conf` |
| `CSM_TEMPLATE_SOURCE` | `gitlab` | Source for the templates feature: `gitlab`\|`codeberg`\|`github` |
| `CSM_TEMPLATE_BRANCH` | `main` | Branch/ref for template fetches |
| `CSM_TEMPLATE_REPO_NAME` | `csm_templates` | Template repository name |
| `CSM_TEMPLATE_UPDATE_INTERVAL` | 7 | Reserved for future use — not yet applied |
| `CSM_TEMPLATE_GITLAB_OWNER` | `techtinker` | GitLab owner/namespace for templates |
| `CSM_TEMPLATE_CODEBERG_OWNER` | `techtinker` | Codeberg owner for templates |
| `CSM_TEMPLATE_GITHUB_OWNER` | `techtinker-homelab` | GitHub owner for templates |
| `CSM_CORE_SOURCE` | `gitlab` | Source for `csm.sh`/installer self-update: `gitlab`\|`codeberg`\|`github` |
| `CSM_CORE_BRANCH` | `main` | Branch/ref for core self-update fetches |
| `CSM_CORE_REPO_NAME` | `container-stack-manager` | Core repository name |
| `CSM_CORE_GITLAB_OWNER` | `techtinker` | GitLab owner/namespace for core self-update |
| `CSM_CORE_CODEBERG_OWNER` | `techtinker` | Codeberg owner for core self-update |
| `CSM_CORE_GITHUB_OWNER` | `techtinker-homelab` | GitHub owner for core self-update |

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
