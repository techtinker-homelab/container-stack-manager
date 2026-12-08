# Installing Container Stack Manager

This guide covers installing, updating, migrating, and uninstalling CSM via
`install-csm.sh`. For day-to-day usage once installed, see the
[README](README.md#command-reference).

---

## Prerequisites

**A Linux host** (Debian, Ubuntu, Fedora, Arch, and similar). You do not need
a container runtime pre-installed — the installer can install Docker or
Podman for you.

| Requirement | User install | System install |
|---|---|---|
| bash ≥ 4.4 | required | required |
| sudo or root | not needed | required |
| `curl` | required (for the standalone bootstrap path) | required |

Docker or Podman will be detected automatically, or installed for you if
neither is present.

---

## Getting the installer

There are two ways to get `install-csm.sh` onto the host:

### Option A — clone the repository (recommended if you want the source handy)

```bash
mkdir -p ~/git
git clone https://gitlab.com/techtinker/container-stack-manager.git ~/git/container-stack-manager
cd ~/git/container-stack-manager
chmod +x install-csm.sh
```

### Option B — standalone one-file download

`install-csm.sh` can bootstrap everything else it needs. If it doesn't find a
`VERSION` file and `csm.sh` next to itself, it automatically fetches them
(and `local.env`/`local.yml`/`swarm.env`/`swarm.yml`) over HTTPS from GitLab,
falling back to GitHub if GitLab is unreachable. This means you only need to
download the one file:

```bash
curl -fsSL https://gitlab.com/techtinker/container-stack-manager/-/raw/main/install-csm.sh -o install-csm.sh
chmod +x install-csm.sh
./install-csm.sh
```

Fetched files land in `<CSM_CONFIGS>/.source`, which is recorded as
`CSM_REPO_PATH`, so later `csm -v u` self-updates keep working the same way as
a full clone. (`CSM_REPO_PATH` is always derived: the directory the installer
runs from when it holds `csm.sh`, otherwise that cache.) When a newer
standalone installer is run later, the cached files are fetched again to match
its version. If you're pointing at a fork or mirror, set
`CSM_CORE_SOURCE` (`gitlab`|`codeberg`|`github`), `CSM_CORE_BRANCH`, and the
matching `CSM_CORE_*_OWNER` variable before running the installer.

---

## Install modes

| Mode | Flag | Stacks directory | Binary location | Requires sudo |
|---|---|---|---|---|
| User (default) | _(none)_ / `--user` | `$HOME/stacks` | `~/.local/bin/csm` | no |
| System | `--system` | `/srv/stacks` | `/usr/local/bin/csm` | yes |

Both modes also link the short name `sm` beside `csm` in the same directory. An
existing `sm` from another tool is left alone and the short name is skipped.

A system install also creates a `~/stacks → /srv/stacks` convenience symlink
and a shared runtime group (`docker` or `podman`, GID 2000 by default) so
multiple local users can manage the same stacks.

---

## Installer flags

| Flag | Description |
|---|---|
| `-h`, `--help` | Show help text |
| `-v`, `--version` | Show installer version |
| `-f`, `--force` | Overwrite script and config files without confirmation prompts |
| `-d`, `--dry-run` | Show what would be done without making any changes (no runtime is installed, no service started, nothing written) |
| `-b`, `--debug` | Enable verbose step-by-step logging |
| `--user` | User install: `$HOME/stacks` + `~/.local/bin` (default; no sudo). Refused when a system install exists; move it with `--migrate user`. |
| `--system` | System install: `/srv/stacks` + `/usr/local/bin` (requires sudo). Refused when a user install exists; move it with `--migrate system`. |
| `-m`, `--migrate <system\|user>` | Move an existing install between tiers — see [Migrating between tiers](#migrating-between-tiers) |
| `-u`, `--update` | Update the installed `csm.sh` to the version bundled with this installer — see [Updating CSM](#updating-csm) |
| `-r`, `--remove` | Uninstall CSM — see [Uninstalling](#uninstalling) |

Short flags combine, since they're parsed with real `getopt`: `-fdb` means
force + dry-run + debug in one go.

```bash
./install-csm.sh -d          # Dry run: see what would happen, change nothing
./install-csm.sh -f          # Force a user install, skip prompts
./install-csm.sh -fdb        # Force + dry-run + debug, all at once
./install-csm.sh -f --system # Force a system install, skip prompts (needs sudo)
./install-csm.sh -m system   # Migrate an existing user install to system
./install-csm.sh -u          # Update the installed csm.sh
./install-csm.sh -r          # Uninstall
```

---

## Step-by-step

1. **Get the installer** (see [Getting the installer](#getting-the-installer)
   above) and make sure it's executable: `chmod +x install-csm.sh`.

2. **(Optional) Customize the installation** by setting variables for the
   run:
   ```bash
   export CSM_DIR="$HOME/containers"   # default: $HOME/stacks (user) or /srv/stacks (system)
   export CSM_UID=1005                 # default: current user
   ./install-csm.sh
   ```
   `sudo` does not pass exported variables on, so for a system install put
   them on the `sudo` command line instead:
   ```bash
   sudo CSM_DIR=/opt/docker CSM_GID=987 ./install-csm.sh --system
   ```
   A variable set this way wins over the value saved in an existing
   `user.conf` and is written back to it (see
   [Configuration](README.md#configuration) in the README). `CSM_GID` only
   matters for a system install, and an existing `docker`/`podman` group's
   real GID always takes its place.

3. **Run the installer:**

   **User install** (default — installs to `$HOME/stacks`, no sudo required;
   running it under `sudo` is refused because it would leave root-owned files
   in your home):
   ```bash
   ./install-csm.sh
   ```

   **System install** (installs to `/srv/stacks`, requires sudo):
   ```bash
   sudo ./install-csm.sh --system
   ```

   Add `-f` to skip confirmation prompts:
   ```bash
   ./install-csm.sh -f                # force user install
   sudo ./install-csm.sh -f --system  # force system install
   ```

4. **The installer will:**
   1. Detect your package manager
   2. Prompt for (or accept defaults for) `CSM_GID`, `CSM_UID`, `CSM_DIR`,
      `CSM_RUNTIME`, the two network names, and backup retention/compression;
      the values you enter are used for the rest of the run
   3. Detect Docker or Podman, or offer to install one if neither is found
      (Docker through the get.docker.com script, Podman together with
      `podman-compose` through the package manager), and record the runtime
      in `CSM_RUNTIME`
   4. _(System only)_ Create the runtime group (`docker` or `podman`) at the
      configured GID if absent; _(both tiers)_ offer to add your user to an
      existing runtime group
   5. Check that the container service is running (starting it if needed);
      for Podman this is your user's `podman.socket`
   6. Create the `external_edge` network and the `internal_only` network
      (the latter with `--internal`), as the user who will run `csm`
   7. Build the directory structure under `CSM_DIR`
   8. Copy core files (`csm.sh`, the compose/env templates) into `.configs/`
      and write `user.conf`. A compose/env template you have edited is kept,
      and the shipped version is saved beside it as `<name>.new`; `-f`
      replaces it
   9. Symlink `csm` and the short name `sm` into `/usr/local/bin` (system) or
      `~/.local/bin` (user)
   10. _(System only)_ Create the `~/stacks` convenience symlink and verify
       group ownership on `CSM_DIR`

---

## Post-Installation

- _(System install)_ **NOTE:** If you were added to the runtime group,
  **log out and log back in** so group membership takes effect before using
  `csm`.
- _(User install)_ Ensure `~/.local/bin` is in your `PATH` (the installer
  will remind you if it isn't):
  ```bash
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc  # or ~/.zshrc
  ```
- Customize your setup by editing `user.conf`:
  ```bash
  csm config edit
  ```
- View your stacks and the full command list:
  ```bash
  csm ls
  csm --help
  ```

---

## Updating CSM

Two equivalent ways to update an existing install to the latest `csm.sh`:

```bash
csm -v u              # short form, from anywhere
csm --version update  # long form, same effect
```

or run the installer's update mode directly:

```bash
./install-csm.sh --update   # or -u
```

Either path backs up the currently-installed `csm.sh` into
`CSM_BACKUPS/csm-<timestamp>.sh` before replacing it, then refreshes the
`csm`/`~/stacks` symlinks and updates `CSM_VERSION` in `user.conf` (the
version only changes when `csm.sh` was actually replaced; when the new
`csm.sh` cannot be downloaded, the update stops and nothing changes). If you
installed via the standalone path (no git checkout), `csm -v u` first
downloads `install-csm.sh`, `VERSION`, `csm.sh` and the compose/env templates
over HTTPS from `CSM_CORE_SOURCE` (falling back to GitHub) into
`CSM_REPO_PATH`; if any of the first three cannot be downloaded, the copy
already there is used unchanged. If you cloned the repo, it does a `git pull
--ff-only` in `CSM_REPO_PATH` instead. Run `hash -r` (or open a new shell)
afterward so your shell picks up the updated binary.

`csm --dry-run -v u` shows what an update would do, and `--force` skips its
prompt; both are passed on to the installer. The installer finds an existing
install through the `csm` command link, so an install in a custom `CSM_DIR`
is updated in place.

---

## Migrating between tiers

Move an existing install between the user tier (`$HOME/stacks`) and the
system tier (`/srv/stacks`):

```bash
csm --migrate system     # or: csm -m system / csm mg system
csm --migrate user       # or: csm -m user   / csm mg user
```

or directly via the installer:

```bash
./install-csm.sh --migrate system
./install-csm.sh --migrate user
```

Migrating requires sudo whenever system is involved on either end. Prefer
`csm --migrate`: it stops running stacks as you before handing over to the
installer, which matters for rootless Podman. It will:

1. Stop every running stack under the current `CSM_DIR` (using the currently
   installed `csm.sh`) and check every installed runtime to confirm it. A
   stack that cannot be confirmed stopped ends the migration before anything
   moves (`--force` continues anyway).
2. Warn about any stack whose compose file or `.env` mentions an absolute
   path under the old `CSM_DIR` — these need a manual review after the move,
   since the path itself is moving.
3. Move `CSM_DIR` to the new location (`mv`, preserving stack contents,
   container bind-mounts, and any container-internal ownership exactly).
4. Re-derive config paths, rewrite `user.conf`, and refresh symlinks for the
   new tier. (The target tier's runtime group is settled before the move, so
   a problem there leaves the install where it was.)
5. Leave stacks stopped — run `csm up <stack>` for each one once you've
   reviewed the bind-mount warnings (if any).

---

## Uninstalling

```bash
./install-csm.sh --remove   # or -r
```

By default this removes only the `csm` symlink(s) and the installed
`csm.sh` core script — your stacks, `user.conf`, and templates are left
untouched. Combine with `-f`/`--force` to also remove `user.conf` and the
template/env files in `.configs/` (still never touches `CSM_DIR`'s stack
directories or `.backups/`):

```bash
./install-csm.sh --remove --force
```

Uninstalling does **not** stop or delete any running stacks, their data, or
backups — use `csm --purge` beforehand if you also want those gone (see the
[Command Reference](README.md#command-reference) in the README).

---

## Troubleshooting

- **"permission denied" running `docker`/`podman` commands** — you were
  likely just added to the runtime group; log out and back in (or run
  `newgrp docker`) so the new group membership takes effect.
- **`csm: command not found`** — for a user install, `~/.local/bin` isn't on
  your `PATH` yet; add the `export PATH=...` line from
  [Post-Installation](#post-installation) to your shell rc and restart your
  shell.
- **`csm` uses a different runtime after updating from 1.6.0** — 1.6.0 never
  read `CSM_RUNTIME`. The 1.6.1 installer replaces the stored value with the
  runtime 1.6.0 was really using and prints a warning when they differ; set
  `CSM_RUNTIME` in `user.conf` to choose a runtime explicitly.
- **Old behavior after `csm -v u`** — run `hash -r` or open a new terminal;
  bash caches the old binary's location for the current shell session.
- **System install commands fail without sudo** — anything that touches
  `/srv/stacks`, `/usr/local/bin`, or the runtime group needs root; re-run
  with `sudo`.
- **"Another instance of the CSM Installer is already running"** — a
  previous run is still active, or its lockfile (`/var/lock/csm-install.lock`
  or `~/.cache/csm-install.lock`) was left behind by a crashed run; confirm
  no installer process is actually running, then remove the lockfile.
