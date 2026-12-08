# CSM To-Do

## Planned

### Templating roadmap (v1.6.1 → v1.11.0)

_Status: proposed, not started. Replying "approved" accepts every default under "Decisions to confirm"._

Code references are `file:line` as of commit `9b2ca8c` (v1.6.0, before the 1.6.1 fix pass); read them with `git show 9b2ca8c:csm.sh`. Function names are the same in 1.6.1. Bash behaviours marked "checked" were run on bash 5.3.9. Forge raw-URL shapes for tags and commits, and third-party `.env` parser behaviour, could not be checked offline and are listed as risks.

#### Design summary

A template is an ordinary compose file that uses only standard `${VAR}` interpolation, plus an optional `template.conf` data file declaring typed variables. CSM never rewrites compose. At create time it writes the stack's `.env`: a managed block of built-ins (stack name and slug, networks, socket, UID/GID, timezone, domain) followed by the resolved template answers, in a literal-only dialect that compose and `_load_stack_env` (csm.sh:1143) read identically. A single-pass `__CSM_NAME__` token scanner covers only non-compose payload files and the legacy `CSM_NETWORK_PLACEHOLDER`. Local/swarm differences are whole-file variants. Fetching stays per-file HTTPS through one capped, validating entry point. A per-template `SHA256SUMS` enumerates and verifies multi-file templates, and its digest is the template's identity. Stacks are built in a staging directory and renamed into place. No new `user.conf` keys are added.

#### Decisions to confirm

Replying "approved" accepts every default below.

1. **Stack-variable names, frozen at first publish.** Default: `STACK_NAME`, `STACK_SLUG`, `STACK_DIR`, `STACKS_DIR`, `STACK_SCOPE`, `NET_EXTERNAL`, `NET_INTERNAL`, `RUNTIME_SOCKET`, `PUID`, `PGID`, `TZ`, `DOMAIN`. None starts with `CSM_`.
2. **Token spelling** for non-compose files. Default: `__CSM_<NAME>__`.
3. **Command additions.** Default: top-level `csm env` (`ev`), `csm ed <stack> --env`, `csm cg values`, and `--template <t>` on `create` with no `-t` short form.
4. **No new `user.conf` keys.** Default: the directory source and pins are value prefixes of existing keys (`CSM_TEMPLATE_SOURCE="dir:/abs/path"`, `CSM_TEMPLATE_BRANCH="commit:<40-hex>"`); site values live in `${CSM_CONFIGS}/values.conf`.
5. **Secrets sink.** Default: `.env` (mode 660 on system installs); `<stack>/.secrets/<name>` is opt-in per variable.
6. **No approval gate.** Default: `tm new` prints a review summary and creates files only; nothing deploys until `csm up`. `--digest <hex>` is the strict option for scripts.
7. **`tm update` asks on a terminal** before replacing a changed cached template (from Phase 1). Default: yes; non-interactive runs replace and report, as today.
8. **Manifest caching.** Default: from Phase 5, `tm list` uses a cached manifest up to `CSM_TEMPLATE_UPDATE_INTERVAL` days old. Existing installs already persist 7 (install-csm.sh:133); `0` keeps today's refresh-every-call.
9. **Scaffold refresh.** Default: `csm -v u` replaces `.configs/{local,swarm}.{yml,env}` only when their sha256 matches a previously shipped version; otherwise it writes `<file>.new`.
10. **Old clients.** Default: the templates repo keeps `compose.yml` and the frozen `manifest`; 1.6.x is best-effort and fails loudly through `${VAR:?…}` messages when a template needs answers.
11. **`PGID` on system installs.** Default: keep `csm_gid` (the runtime-group GID, csm.sh:349-353), overridable in `values.conf`.
12. **Forges.** Default: GitLab is canonical, Codeberg and GitHub are push mirrors, and the client never falls back across forges.

#### Key decisions

**K1. Substitution syntax and where rendering happens**
- Recommend: templates use `${VAR}`, `${VAR:-default}` and `${VAR:?message}` in values only. The runtime interpolates at deploy; CSM renders only `.env`, at create.
  - Names that are YAML keys move into values: `networks: {edge: {external: true, name: "${NET_EXTERNAL:-external_edge}"}}` and list-form labels (`- traefik.http.routers.${STACK_SLUG}.rule=…`).
  - Tokens `__CSM_<NAME>__` (NAME = `[A-Z][A-Z0-9]*(_[A-Z0-9]+)*`) apply only to files a template lists under `render`, never to compose files.
  - `CSM_NETWORK_PLACEHOLDER` stays as a compose-only alias for `NET_EXTERNAL`.
- Alternative: a CSM token engine that rewrites compose at create time.
- Why:
  - `_load_stack_env` already carries `.env` to `docker stack deploy` (csm.sh:1228, 1306, 1325, 1350), so bash never touches YAML.
  - The installed compose file stays byte-identical to the fetched one and remains checkable with `compose config`.
  - A later change is an `.env` edit; `stack_rename` is a bare `mv` today (csm.sh:937).
  - `@` cannot start a YAML plain scalar, so `@@NAME@@` is wrong for YAML payloads.

**K2. Stack-variable namespace, `.env` dialect, key policy**
- Recommend:
  - Built-ins never use a name `_load_conf` allowlists (csm.sh:445-456).
  - Every line CSM writes is `KEY=value`, bare (`^[A-Za-z0-9_./:@%+,=-]*$`) or single-quoted, one line per key.
  - Rejected in values: `'`, `"`, backslash, backtick, newline, control bytes, and `${`.
  - Keys pass one `_env_key_ok`, used by the writer, the template validator and `_load_stack_env`: `^[A-Za-z_][A-Za-z0-9_]*$` minus a reserved set. Template-declared names are uppercase only.
  - Reserved: `CSM_*`, `PATH`, `HOME`, `USER`, `SHELL`, `IFS`, `ENV`, `TMPDIR`, `LD_*`, `BASH*`, `DOCKER_*`, `COMPOSE_*`, `PODMAN_*`, `CONTAINER*`, `BUILDKIT_*`, `BUILDX_*`, `GODEBUG`, `SSL_CERT_*`, `CURL_*`, `GIT_*`, `SSH_*`, `XDG_*`, `SUDO_*`, `EDITOR`, `VISUAL`, `PAGER`, proxy variables in both cases.
  - A template or scaffold env file is never copied verbatim; each line is parsed and re-emitted.
- Alternative: teach `_load_stack_env` full dotenv semantics.
- Why:
  - Since 1.6.1 the `.env` pairs reach only the deploy command (through `env`, skipping `PATH`, `IFS`, `ENV`, `BASH_ENV` and `LD_*`), but a template env can still set `DOCKER_HOST`, `DOCKER_CONTEXT` or `COMPOSE_*` for that command, which redirects the deploy.
  - An exported `CSM_NET_EXTERNAL` beats `user.conf` (csm.sh:472-476).
  - The literal subset is the only form all three parsers can be expected to agree on.

**K3. Template metadata format and grammar**
- Recommend: one `template.conf` per template with flat `key = value` header lines, then `[var NAME]` sections.
  - It is parsed line by line into associative arrays with per-context key allowlists, like `_load_conf` (csm.sh:438-493). There are no escapes, continuations or expansion.
  - The first key must be `format = <integer>`, compared with a constant in csm.sh. A higher value, an unknown section kind or an unknown `type` is refused; an unknown key is a client WARN and a lint failure.
  - The roadmap needs two levels: 1 (variables, Phase 3) and 2 (variants, files, dirs, render, file secrets, Phase 4).
- Alternative: positional pipe records, or an `x-csm:` block inside compose.
- Why: positional fields cannot grow, which is the same problem as csm.sh:2225. `x-csm` needs a YAML parser. `csm_version` is `unknown` outside an install (csm.sh:526), so a minimum-version key cannot gate anything.

**K4. Manifest evolution and backward compatibility**
- Recommend: freeze `manifest` at `name[|scope[|description]]`. The client change is that scope is enforced. All other metadata lives in `template.conf`, fetched with the template. From Phase 4 the manifest is generated by `csm tm index`. `compose.yml` stays required in every template.
- Alternative: a second root index (`index` / `manifest.v2`) with version, digest, tags and serial.
- Why: csm.sh:2225 puts everything after the second `|` into the description, so appended fields would corrupt 1.6.x listings. A root index adds a second grammar and a rollback counter for a catalog of about eight templates. Keeping `compose.yml` required keeps the cache checks at csm.sh:2288, 2310 and 2367 valid.

**K5. Fetch transport and enumeration**
- Recommend: per-file raw HTTPS behind one function, `_tmpl_get`, which validates the relative path, caps bytes during download and refuses non-text for machine-read files.
  - Without `SHA256SUMS`, the file list is fixed names: `compose.yml` (required), `template.conf`, `README.md`, legacy `.env`.
  - With `SHA256SUMS`, the list is exactly its entries. Extra files, variants and `files/` are possible only with it.
  - A `dir:` source reads a local checkout, enumerates with `find`, and bypasses the cache so author edits are visible at once.
- Alternative: forge archive tarballs.
- Why: it reuses the hardened curl call (csm.sh:2175-2180) and the three URL shapes in `_template_url`. The remote never chooses a filesystem path, and there is no untrusted tar extraction.

**K6. Integrity and pinning**
- Recommend, in layers:
  1. HTTPS to a host derived in code, with `curl -q` and a hard byte cap.
  2. Template digest = sha256 of the canonical sums listing. It is the repo's `SHA256SUMS` when present, otherwise synthesized from the cached files. It is recorded in `<cache>/<name>/.csm-origin`, shown in the summary, and written to `<stack>/.csm-template`.
  3. `tm new` snapshots the cache into a private staging dir, verifies the snapshot against the stamp, and builds only from the snapshot.
  4. Template bodies change only through `tm fetch` or `tm update`; auto-refresh touches the manifest only.
  5. Pins: `CSM_TEMPLATE_BRANCH="tag:<t>"` or `"commit:<40-hex>"`. A commit pin is forge-enforced; tags are mutable.
  6. `--digest <hex>` on `tm new` is the one client-verified pin.
- Alternative: signatures, or a digest-bound approval lock.
- Why: same-origin checksums prove consistency, not authorship, and the docs say so. Signatures need tools and key distribution outside the constraints. A lock adds friction and shared state in a group-writable cache (install-csm.sh:1437-1439).

**K7. Per-scope variants**
- Recommend: optional `compose.local.yml` and `compose.swarm.yml` replace `compose.yml` for that scope and are installed as the stack's single `compose.yml`. `scopes` in `template.conf` (or the manifest scope for legacy templates) gates what is allowed.
  - Resolution order: explicit `--local|--swarm`, then a single-scope template, then ingress detection. A mismatch exits.
- Alternative: conditional blocks, or override files merged at deploy.
- Why: `_find_compose_file` and every `stack_ops` branch assume one file (csm.sh:695-711, 1229, 1245). The local/swarm delta is structural (`labels:` at local.yml:19 against `deploy.labels` at swarm.yml:17-22).

**K8. Secrets and prompted values**
- Recommend:
  - Resolution order: `--set`, `--answers` file, site value (`shared = yes` only), prompt, `gen`, `from`, `default`.
  - Prompts appear only when stdin is a terminal (the test at csm.sh:1459). Otherwise the run behaves as `--defaults` and exits listing any required variable without a value.
  - `--force` implies `--defaults` and nothing else.
  - Secrets: `gen = alnum:N` (24-128) or `hex:N` (32-128); hidden prompt; never printed, logged or written to provenance; never generated under `--dry-run`.
  - `--set` is refused for secrets; `--set-file NAME=path`, `--answers` or the prompt carry them.
  - Sink is `.env` by default, or `<stack>/.secrets/<name>` (600 in a 700 dir) with `target = file`.
- Alternative: `docker secret create` at instantiate (`secret_create`, csm.sh:1434), or file secrets by default.
- Why: `secret_create` needs an active swarm (csm.sh:1445) and would touch the runtime during create. Most images read secrets only from env. A 600 bind-mounted file is unreadable to non-root container users, and runtime-group members can already read container env through `inspect`.

**K9. Offline test strategy**
- Recommend: a plain-bash runner (`tests/run.sh`) that executes `bash csm.sh` once per case under `env -i` in a temp sandbox.
  - Logging stubs for `docker`, `podman` and `curl` sit first on `PATH`.
  - Fixtures are served two ways: through the curl stub (exercising the real HTTPS flags) and through the `dir:` source.
  - A source guard on csm.sh:2856 allows table tests of pure functions, each in its own `bash -c`.
- Alternative: bats with a real runtime.
- Why: bats and shellcheck are not installed. `_log EXIT` signals `$$` (csm.sh:126) and top-level `readonly` (csm.sh:46, 56-59, 530) forbids a second source, so one process per case is required. A missing stub must never fall through to a real runtime, so the test `PATH` holds only the stub directory and a symlink farm of the tools csm needs, never `/usr/bin`.

**K10. Phase order**
- Recommend: harness; then safe transport, display and the small client gaps; then the generated `.env`; then variables and prompts; then verified multi-file templates; then freshness, pins and lifecycle.
- Alternative: the full distribution and trust chain before any substitution.
- Why: `create --template`, scope and spellings are small edits at csm.sh:882-891, 2351-2354 and 2849. The protections that matter against a hostile repo (byte cap, sanitizer, key policy, staged create, digest stamp) are all in Phase 1.

**Rulings where the reviewers disagreed**
1. Root index now or later: later; the per-template digest covers identity without a second grammar.
2. Checksum verification before variables: the local digest and stamp ship in Phase 1, repo `SHA256SUMS` in Phase 4 where it first becomes necessary for enumerating extra files.
3. Approval gate: none; it would break non-interactive `csm tm new` (csm.sh:2345-2356 has no prompt today).
4. Secret default sink: `.env`, for the reasons in K8.
5. Format bumps: only when ignoring the addition would build a wrong stack, which gives two levels.
6. `[file]`/`[dir]` sections or wholesale `files/`: wholesale; `SHA256SUMS` is already the explicit, verified file list.
7. Source guard: added, with every sourced case in its own process.
8. Non-terminal runs: implicit `--defaults`, so existing scripted `csm tm new t s` keeps working.
9. `"` and backtick in `.env` values: rejected until a conformance run on real docker and podman shows the parsers agree.
10. Managed block or user lines win: the managed block. Upgraded installs carry `PUID="1000"` and `PGID="2000"` in `.configs/*.env` (local.env:1-2), which would otherwise mask real values.
11. `--force`: skips confirmations and implies `--defaults`; it never bypasses a digest mismatch, a format refusal or a missing-checksums refusal.

**Rules for template data in bash (all phases)**
1. Regex-validate before any use as an array subscript, `printf -v` target, arithmetic operand, path segment or URL segment.
   - Numbers must match `^(0|[1-9][0-9]{0,8})$` and are compared as `10#$n`.
   - Checked: `[[ 'a[$(cmd)]' -gt 0 ]]` and `(( 5 >= x ))` both run the command.
2. No `eval`, `source`, or `declare`/`export` with an unvalidated name.
3. Every template-derived string passes `_tmpl_clean` before `_log` or `printf`.
4. No `sed` or `awk` program is built from data. Literal replacement is concatenation or `${s//"$tok"/"$val"}` with both sides quoted (checked: unquoted, `&` re-inserts the match).
5. Random text is `head -c N /dev/urandom | LC_ALL=C tr -dc …` (checked: the reverse order exits 141 under `pipefail`).
6. Helpers that prompt or create temp paths set globals and never run inside `$(...)`. Every `read` is guarded (checked: a bare `read` at EOF under `set -e` exits).
7. Hash through stdin (`sha256sum < "$f"`) and compare strings; never pass a remote sums file to `sha256sum -c`.
8. Never `install -o`; create under the caller's identity and `chown` only when root, as `stack_fix_perms` does (csm.sh:658).

**Release gates carried over from the 1.6.1 fix pass.** 1.6.1 made `--dry-run` side-effect free for `create`, `tm new` and `tm update`, passes stack `.env` values to the deploy command without exporting them into csm, holds the manifest scope to `local|swarm|any`, and strips C0 control characters from `tm show`. Phase 1 finishes each of these and ships only when these tests pass:
- **G1** `--dry-run` leaves the tree unchanged for `create`, `tm new`, `tm fetch`, `tm update` and `tm list` with no cached manifest.
- **G2** `_load_stack_env` skips every key that fails `_env_key_ok` (the full reserved set in K2, replacing the 1.6.1 skip list).
- **G3** no ESC, C1 or bidi byte reaches the terminal from template-derived text (names in WARN lines, descriptions, `tm show`).

#### Phase 0 — Test harness and characterization (v1.6.2, PATCH)

Goal: make every later acceptance check runnable offline and pin today's behaviour.

- [ ] `csm.sh:2856`: replace with `if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi` (checked: returns 0 under `set -e`; works through the `csm`/`sm` symlinks).
- [ ] `tests/run.sh [glob]`: one sandbox per case, exit 1 on any failure.
- [ ] `tests/lib.sh`:
  - `sandbox` refuses to continue unless `CSM_DIR` is inside the temp dir. The default is `/srv/stacks` (csm.sh:514), which may be a real install.
  - `run_csm` is `env -i PATH=<stubs>:<toolbin> HOME=$T/home USER=tester CSM_DIR=$T/stacks CSM_UID=$(id -u) CSM_NO_COLOR=1 CSM_VERSION=0.0.0-test … bash csm.sh "$@" </dev/null`.
  - `<toolbin>` is a directory of symlinks to an allowlist of tools (bash, coreutils, sed, awk, grep, find, tar, column). `/usr/bin` is never on the test `PATH`, so a missing stub ends in "command not found" instead of reaching a real docker, podman, sudo, systemctl, getent, curl or git.
  - `sourced <fn> <args>` runs `bash -c 'source csm.sh; _color_setup; _detect_os; _setup_variables; "$@"'`.
  - Assertions: `assert_eq`, `assert_tree`, `tree_hash`, `assert_no_ctl` (ESC, C1, bidi), `assert_canary`.
- [ ] `tests/stubs/docker`, `tests/stubs/podman`:
  - Driven by `STUB_RUNTIME`, `STUB_SWARM`, `STUB_INGRESS`.
  - Answer `compose version`, `--version`, `info --format`, `network inspect`, `stack ls` (needed by csm.sh:376).
  - Log argv and environment for `stack deploy` and `compose up`; any other mutating verb logs `FORBIDDEN` and exits 97.
- [ ] `tests/stubs/curl`:
  - Serve mode maps the three raw URL shapes of `_template_url` (csm.sh:2143-2158) onto `STUB_HTTP_ROOT`, logs argv, exits 22 on a missing file and 6 when `STUB_HTTP_DOWN=1`.
  - Tripwire mode logs `NETWORK` and exits 98.
- [ ] `tests/fixtures/repo-legacy/` (manifest, `whoami/{compose.yml,.env,README.md}`, the README.md:302-311 layout) and `tests/fixtures/repo-hostile/` (one directory per attack).
- [ ] `.gitlab-ci.yml`:
  - Add a `tests` job running `bash -n csm.sh install-csm.sh && bash tests/run.sh`.
  - The image needs bash 5, GNU coreutils, curl and util-linux `column` (`_format_tabular_data`, csm.sh:1645; Debian package `bsdextrautils`).
  - Add a non-blocking shellcheck job. The file has only SAST and secret detection today (lines 13-21).
- [ ] `INSTALL.md:17`: state bash ≥ 5.0.
- [ ] VERSION → 1.6.2.

Acceptance:
- `t_syntax`: `bash -n` on both scripts.
- `t_conf_keys_in_sync`: the allowlists at csm.sh:445-456 and install-csm.sh:337-348 are identical and equal `csm_var_order` (install-csm.sh:505-541), extracted textually.
- `t_char_manifest`, `t_char_url` (three forges × `web|raw`), `t_char_require_name`: sourced table tests of 1.6.0 behaviour.
- `t_char_tm_roundtrip`: `tm list|fetch|new|update|rm` against `repo-legacy` through the curl stub; the stub log shows `--proto =https`.
- `t_char_create`: `csm create demo --local` tree equals golden.
- Cases for G1-G3 that 1.6.1 does not yet satisfy are recorded as expected failures.

Risks: stubs model only the probes csm makes. `install-csm.sh` stays covered only by static checks, since it cannot be HOME-sandboxed.

#### Phase 1 — One door, safe display, client gaps (v1.7.0)

Goal: all template I/O goes through one validated function, nothing template-derived reaches the terminal raw, and the small unfinished client pieces work. No new file formats.

```bash
csm templates list                        # alias of: csm tm list (since 1.6.1)
csm tm show traefik [README.md]           # prints the cached copy, sanitized; fetches it if absent
csm tm info traefik                       # manifest row, source, digest, file list, README
csm tm search proxy                       # literal, case-insensitive, over name and description
csm tm new whoami                         # stack name defaults to the template name
csm tm new traefik proxy --local          # manifest scope is enforced
csm tm new traefik proxy --digest 9f2c…   # exits unless the cached digest matches
csm tm new ./traefik proxy                # template taken from a local directory
csm create proxy --template traefik       # same code path as tm new
CSM_TEMPLATE_SOURCE=dir:$PWD csm tm lint .   # no docker or podman needed
```

Scope resolution (`_tmpl_scope_for`); podman with `--swarm` always exits:

| Template scope | podman | docker, no ingress | docker, ingress |
|---|---|---|---|
| `local` | local | local | local with INFO; `--swarm` exits |
| `swarm` | exit | exit; `--swarm` proceeds with WARN | swarm; `--local` exits |
| `any` or absent | local | local; `--swarm` allowed | swarm; `--local` allowed |

csm.sh, new:
- [ ] `_tmpl_source_id`: prints `gitlab:techtinker/csm_templates@main` or `dir:/path`. It replaces the bare `${CSM_TEMPLATE_SOURCE:-gitlab}` in messages at 2209, 2264, 2305, 2331, 2360.
- [ ] `_tmpl_relpath_ok`: every segment matches `^[A-Za-z0-9][A-Za-z0-9_.-]*$`, depth ≤ 6, length ≤ 200. The one literal exception is `<name>/.env`.
- [ ] `_tmpl_get <relpath> <dest> [max=262144]`, the only reader of the template source:
  - `dir:` source: absolute existing root, regular non-symlink file, `readlink -f` containment, size checked before `cp`.
  - Remote: `curl -q --proto '=https' --proto-redir '=https' --tlsv1.2 --max-redirs 3 -fsSL --connect-timeout 10 --max-time 20 "$url" | head -c $((max+1))`, rejected when empty or over `max`.
  - Proxy and CA environment variables are honoured and documented.
- [ ] `_tmpl_text_ok <file>`: rejects NUL, C0 except `\n` and `\t`, DEL, UTF-8 C1 (`C2 80-9F`) and bidi controls (`E2 80 AA-AE`, `E2 81 A6-A9`) in compose, env, manifest and metadata files.
- [ ] `_tmpl_clean <string>` (sets `_tmpl_clean_out`) and `_tmpl_print_safe <file>`: strip the same byte classes (checked in pure bash under `LC_ALL=C`).
- [ ] `_tmpl_sha256 <file>` (stdin hashing; sha256sum, then shasum, then openssl) and `_tmpl_digest <dir>` (sha256 of the sorted `hash␠␠path` listing).
- [ ] `_env_key_ok`, `_env_value_ok`, `_env_parse_line`, `_env_emit` (K2).
- [ ] `_tmpl_cache_ok <name>`: real directory, regular `compose.yml`, `.csm-origin` source equal to `_tmpl_source_id` (a stamp-less legacy cache is accepted). Used at 2288, 2310 and 2367.
- [ ] `_tmpl_stage_new`, `_tmpl_stage_commit`:
  - Stage is `mktemp -d "${csm_templates}/.stage.XXXXXX"`.
  - `mkdir "${csm_templates}/.lock.d"` serializes swaps.
  - The previous generation is kept in `.prev/<name>`, and `.csm-origin` (`source`, `digest`, `fetched`) is written last.
  - Own stages older than a day are swept.
- [ ] `_cleanup_add` plus `trap _cleanup_run EXIT`, registered in `main`. The `TERM` trap at csm.sh:93 still exits, which runs it.
- [ ] `_tmpl_subst_line` (sets `_tmpl_line`), the single-pass scanner (checked: a value containing a token is not rescanned; `__CSM_STACK___db` parses as token plus `_db`):
  ```bash
  # Replaces each token once, left to right; inserted text is never rescanned.
  _tmpl_subst_line() {
      local rest="$1" out="" tok name
      local re='(__CSM_([A-Z][A-Z0-9]*(_[A-Z0-9]+)*)__|CSM_NETWORK_PLACEHOLDER)'
      while [[ "$rest" =~ $re ]]; do
          tok="${BASH_REMATCH[1]}" name="${BASH_REMATCH[2]}"
          [[ "$tok" == CSM_NETWORK_PLACEHOLDER ]] && name="NET_EXTERNAL"
          [[ -v "_tmpl_vars[$name]" ]] || { _tmpl_unknown+=("$name"); return 1; }
          out+="${rest%%"$tok"*}${_tmpl_vars[$name]}"
          rest="${rest#*"$tok"}"
      done
      _tmpl_line="${out}${rest}"
  }
  ```
  In this phase only the alias is active, with `NET_EXTERNAL` held to the name allowlist.
- [ ] `_tmpl_scope_for <template> <flag>`: the table above, read from the cached manifest row.
- [ ] `_tmpl_risk_scan <compose>`: advisory lines for socket mounts, `privileged`, host network or pid, `cap_add`, `devices`, absolute binds, `build:`, `include:`, `extends:`, and `env_file:` or `file:` with absolute or `..` paths.
- [ ] `_tmpl_instantiate <template> <stack> <scope>`:
  1. Ensure cached. Under `--dry-run` with an uncached template, fetch into a private temp dir outside the cache.
  2. Snapshot the cache into `mktemp -d "${csm_dir}/.csm-new.XXXXXX"`, refusing symlinks and non-regular files. `_list_stack_dirs` skips dot-directories (csm.sh:689).
  3. Verify the snapshot digest against the stamp and `--digest`.
  4. Build the plan and print the summary (source, digest, files and destinations, risk lines).
  5. Under `--dry-run`, stop here.
  6. Write compose (alias pass), the re-emitted `.env`, the `certs/` rule for proxy names (csm.sh:809-823), the scope marker and `.csm-template` into the stage.
  7. `_apply_standard_perms`, and `chown` only when root.
  8. Re-check that the target is absent, then rename (`mv -T` where available).
  9. Print next steps (`csm ed <stack>`, `csm up <stack>`, and `csm net create` when the edge network is missing).
- [ ] `_tmpl_lint <dir>` and the `lint` action (output `path:line: message`, exit 1 on error):
  - the manifest parses strictly, names are unique and allowlisted;
  - every listed name has a regular `compose.yml`, and every such directory is listed (`_*` and dot-directories ignored);
  - no symlinks or executables;
  - at most 64 files of at most 256 KiB each;
  - `_tmpl_text_ok` passes, and `compose.yml` does not start with `<`;
  - legacy `.env` lines pass `_env_key_ok` and `_env_value_ok`;
  - no `include:`, `extends:` or `build:`.

csm.sh, modified:
- [ ] `main`:
  - Route the `tm` words through the early `case` (2807-2820), before `_check_prereqs` (2822). `new` calls `_check_prereqs` itself.
- [ ] `_load_stack_env`: replace the 1.6.1 skip list with `_env_key_ok`, with a sanitized WARN (gate G2).
- [ ] `_tmpl_sync_manifest` (2201) and `_tmpl_fetch` (2246-2281): use `_tmpl_get`, stage and swap. No cache write under `--dry-run`.
- [ ] `_tmpl_parse_manifest`: pass the name through `_tmpl_clean` before the invalid-name WARN (scope is held to `local|swarm|any` since 1.6.1).
- [ ] `manage_template`:
  - `show <t> [file]`: cache-first, through `_tmpl_print_safe`.
  - `info`, `search`, `lint`, `help`: one word each, no extra aliases.
  - `new <t|./dir> [stack] [--local|--swarm] [--digest H]`.
  - `update`: prints `<name> <old8> -> <new8>` per changed template; on a terminal it asks before each swap.
  - Unknown action: when it names a known template, hint `csm tm new <t> <stack>`.
- [ ] `_create_one_stack` (787-795, 826-838, 857-863): delegate to `_tmpl_instantiate` when `$3` is set. The built-in path is unchanged.
- [ ] `stack_create` (882-891):
  - Index-based parser accepting `--template <t>` and `--template=<t>`.
  - At most one stack name with a template; no name means the template's name.
  - A plain `csm create <name>` that matches a cached manifest row prints a hint.
- [ ] `show_help` (2644-2646, 2682-2688, 2687).

Docs and repo:
- [ ] README Templates section and command table.
- [ ] README states that a deployed template is as privileged as the runtime, and that the summary is advisory.
- [ ] Templates repo: publish in today's layout with `manifest`, `whoami`, `traefik` (local) and `uptime-kuma`.
  - Compose files use `CSM_NETWORK_PLACEHOLDER` and `${X:?message}` for required values.
  - CI runs `csm tm lint .` with `csm.sh` pinned by `csm.lock`.
- [ ] VERSION → 1.7.0.

Acceptance:
- Gates G1, G2 (`LD_PRELOAD`, `DOCKER_HOST`, `COMPOSE_PROJECT_NAME` absent from the docker stub's env dump) and G3.
- `t_alias_templates`; `t_tm_no_runtime` (runtime stub log empty for list, show, info, search, lint).
- `t_get_cap`: an oversize body is rejected and nothing is left in the cache.
- `t_get_dir`: a symlink leaving the root is refused.
- `t_show_cached`: no curl request when cached; the fixture with `ESC[2J`, an OSC title and `C2 9B` prints no control byte.
- `t_scope_matrix`: every cell of the table.
- `t_create_template`: equals `tm new` tree; `csm create a b --template x` is a usage error.
- `t_env_reemit`: a template `.env` with `LD_PRELOAD`, `PATH`, `CSM_DIR` has them dropped with a WARN.
- `t_digest_flag`; `t_snapshot`: a cached byte changed after fetch makes `tm new` refuse.
- `t_update_report`: unchanged templates are untouched, a changed one is listed, and `.prev` holds the old copy.
- `t_stage_failure`: a fixture that fails mid-apply leaves neither `<stack>/` nor `.csm-new.*`.
- `t_hostile_names` (`../x`, `a/b`, a symlinked `compose.yml`): the canary is untouched.
- `t_system_tier` (`CSM_SYSTEM_INSTALL=1`, `CSM_GID=$(id -g)`, 2770 root): dirs 2770, files 660.
- `t_foreign_uid`: create succeeds as non-root with a foreign `CSM_UID`.
- `t_lint_rules`: one broken fixture per rule.

Risks:
- `tm new` may pick a different scope than 1.6.0 for templates that declare one.
- `show` gains a cache write.
- Reserved keys in existing swarm `.env` files are skipped at deploy.
- Largest phase; land it as three commits (transport and display, dispatcher and scope, instantiate).

#### Phase 2 — Generated `.env` and built-ins (v1.8.0)

Goal: every new stack gets a complete `.env`, so compose references to CSM values work in both scopes with no compose rewriting.

```bash
csm create blog                    # .env carries the managed block
csm --dry-run create blog2         # prints the plan and the .env; creates nothing
csm cg values DOMAIN=home.example.com TZ=Europe/Berlin
csm env blog                       # rewrite the managed block from current config
csm env --all                      # after a tier migration
csm ed blog --env                  # open .env in $EDITOR
```
```
# >>> csm:managed (rewritten by 'csm env <stack>'; add your own lines below)
STACK_NAME=blog
STACK_SLUG=blog
STACK_DIR=/home/u/stacks/blog
STACKS_DIR=/home/u/stacks
STACK_SCOPE=local
NET_EXTERNAL=external_edge
NET_INTERNAL=internal_only
RUNTIME_SOCKET=/var/run/docker.sock
PUID=1000
PGID=1000
TZ=Europe/Berlin
DOMAIN=home.example.com
# <<< csm:managed
```

| Built-in | Source |
|---|---|
| `STACK_NAME`, `STACK_DIR`, `STACKS_DIR` | stack name, `_get_stack_dir` (csm.sh:679), `csm_dir` |
| `STACK_SLUG` | lowercased name, every run of non-`[a-z0-9]` replaced by `-` |
| `STACK_SCOPE` | target scope |
| `NET_EXTERNAL`, `NET_INTERNAL` | csm.sh:523-524, held to the name allowlist |
| `RUNTIME_SOCKET` | `_runtime_socket` (csm.sh:290-299) |
| `PUID`, `PGID` | `csm_uid`, `csm_gid` (csm.sh:347-364); `values.conf` may override |
| `TZ` | `values.conf`, `$TZ`, `/etc/timezone`, the `/etc/localtime` link target, else `Etc/UTC` |
| `DOMAIN` | `values.conf`; empty if unset |

csm.sh:
- [ ] `_tmpl_builtins <stack> <scope>` (fills `declare -gA _tmpl_vars`, each value validated), `_stack_slug`, `_tz_detect`.
- [ ] `_values_load`, `_values_set` for `${csm_configs}/values.conf`: data only, `_env_parse_line`, atomic write, mode 660. `STACK_*`, `NET_*` and `RUNTIME_SOCKET` are not settable.
- [ ] `_stack_env_write <stage-or-dir> <env-source>`:
  - Writes the managed block, then the re-emitted source lines.
  - A line below the block that defines a built-in is written as `# csm:shadowed KEY=…`.
  - Atomic (`mktemp` in the directory, then `mv`); a symlinked `.env` is refused.
- [ ] `_stack_env_refresh <stack>` and `stack_env`, dispatched as `ev|env|--env <stack>|--all`. `--dry-run` prints the difference.
- [ ] `_compose_refs <file>`: bash-regex scan for `${NAME…}`, skipping `$${` and comment lines.
- [ ] `_create_one_stack` (806-873): the built-in path moves onto the Phase 1 plan/stage code.
  - The `sed` at 831 becomes the scanner; the boilerplate at 840-853 becomes a plan record.
  - When `DOMAIN` is empty and referenced: ask once on a terminal and offer to save; otherwise leave it empty with a WARN naming `csm cg values`.
- [ ] `stack_rename` (924-939): refresh the managed block when one exists.
- [ ] `stack_edit` (941-946): `--env`.
- [ ] `manage_config` (2091-2124): `values [KEY=VALUE…]`, and `show` lists them.
- [ ] `show_help`.

Shipped scaffolds:
- [ ] `local.yml`, `swarm.yml`:
  - network alias `edge` with `name: "${NET_EXTERNAL:-external_edge}"`;
  - `${STACK_SLUG}` in `container_name`, router names and hosts (replacing `whoami` at local.yml:13, 23-35);
  - `${DOMAIN}` in place of `${var_domain}` (local.yml:26, 33, 35; swarm.yml:29, 36, 38), which the env scaffolds define since 1.6.1.
- [ ] `local.env`, `swarm.env`: drop the constants (`PUID`, `PGID`, `STACKS_DIR`, `TZ`, `var_domain`).

install-csm.sh:
- [ ] `_refresh_scaffolds`, called from `_update_csm` after the core script is installed. (1.6.1 keeps any scaffold that differs from the shipped one and writes `<file>.new` on install; `--update` does not touch scaffolds.)
  - Replace a scaffold whose sha256 is in the shipped list, with a backup.
  - Otherwise install `<file>.new` and WARN.
  - Honour `--dry-run`.
- [ ] Seed the list from `git log -- local.yml swarm.yml local.env swarm.env`: every revision shipped up to the release that adds this step.
- [ ] After "Migration complete" (install-csm.sh:2002), print `csm env --all`.

Docs and repo:
- [ ] README: File Layout, Templates, config table, the built-in table. Note that compose lets the shell environment override `.env` on local stacks, while `_load_stack_env` makes `.env` win on swarm.
- [ ] `tests/manual/conformance.sh` (not gating): on a host with docker and podman, confirm the dialect round-trips and `name:` on external networks deploys in both scopes.
- [ ] Templates repo: whoami, traefik and uptime-kuma switch to built-ins. Lint adds: every `${X}` is a built-in or carries `:-` or `:?`; no `${` in a mapping key; no bare `$VAR`.
- [ ] VERSION → 1.8.0.

Acceptance:
- `t_env_golden_{docker_local,docker_swarm,podman}`: the block equals golden with uid and gid normalized.
- `t_env_roundtrip_swarm`: values with spaces, `#`, `=`, `$2y$05$…` and UTF-8 are written, then `csm up` on a `.swarm` stack; the docker stub's env dump is byte-equal.
- `t_env_rejects`: `'`, `"`, backslash, backtick, newline, ESC and `${X}` are refused and nothing is written.
- `t_builtins_disjoint`: built-in names and the `_load_conf` allowlist do not intersect.
- `t_shadowed`: an old `.configs/local.env` with `PUID="1000"` yields the real uid in the block and a commented duplicate.
- `t_legacy_placeholder`: an old scaffold renders the same bytes as the 1.6.0 `sed` rule; `CSM_NET_EXTERNAL='a&b/c'` falls back to `external_edge` with a WARN, as in 1.6.1.
- `t_dry_run_create`, `t_atomic_create`, `t_rename_refresh`, `t_values_roundtrip`, `t_domain_prompt` (sourced, terminal check overridden).
- `t_scaffold_digests`: every `git show <rev>:<file>` digest is in the installer list (skipped outside a checkout).

Risks:
- Third-party `.env` parsing and `name:` on external networks are unverified offline.
- A built-in can no longer be overridden per stack from `.env`; `values.conf` or a literal in compose covers it.
- Slugs can collide (`My_Stack` and `my-stack`).

#### Phase 3 — Declared variables and prompts (v1.9.0)

Goal: templates declare what they need; CSM resolves, validates and writes it (template format 1).

```bash
csm tm info vaultwarden                       # metadata, variables table, notes, README
csm tm info vaultwarden --answers > vw.answers   # KEY=default skeleton
csm tm new vaultwarden vault                  # asks: Subdomain [vault]:
csm tm new vaultwarden vault --defaults
csm tm new vaultwarden vault --set APP_SUBDOMAIN=pw --answers ./vw.answers
csm tm new vaultwarden vault --set-file SMTP_PASSWORD=/run/user/1000/smtp.txt
csm --dry-run create vault --template vaultwarden   # ADMIN_TOKEN = <generated alnum:48>
```

Answers land below the managed block:
```
# >>> csm:template vaultwarden 1.0.0
APP_SUBDOMAIN=vault
ADMIN_TOKEN=…
# <<< csm:template
```

csm.sh:
- [ ] `readonly _tmpl_format_max=1`.
- [ ] `_tmpl_meta_load <dir>`: fills `_tm[key]`, `_tv_order`, `_tv[NAME.attr]`.
  - Names are validated before use as subscripts.
  - Caps: 64 KiB file, 2048-byte lines, 64 sections.
- [ ] `_tmpl_type_ok <type> <value>`: `string`, `int`, `port`, `bool`, `choice`, `host`, `email`, `path`, each a fixed anchored regex.
  - Every value also passes `_env_value_ok` and must not contain `__CSM_` or `CSM_NETWORK_PLACEHOLDER`.
- [ ] `_tmpl_gen <spec>` (sets a global): hex through `od`, alnum through a bounded `head | tr` loop; the length is asserted before use.
- [ ] `_tmpl_is_interactive`, `_tmpl_prompt_var`: `read -r`, or `read -rs` for secrets (as csm.sh:1476). Shows help and `[default]`, re-asks up to three times.
- [ ] `_tmpl_answers_load <file|->`: data only; the allowlist is the declared names.
- [ ] `_tmpl_resolve_vars`:
  - Order as in K8.
  - Only variables referenced by the selected compose file (`_compose_refs`) or marked `required` are resolved.
  - An unknown `--set` name is an error.
  - `shared = yes` values are read from `values.conf`, and a first answer is offered for saving (never a secret).
- [ ] `_tmpl_fetch`: add `template.conf` to the fixed names.
- [ ] `_tmpl_instantiate`:
  - Write the template block.
  - Record `secrets=<names>` in `.csm-template`.
  - Write `<stack>/.gitignore` (`.env`, `.secrets/`) when a secret is stored.
  - Print `note` lines and where the answers went.
- [ ] `stack_create`, `tm new`: `--set`, `--set-file`, `--answers`, `--defaults` (errors without `--template`).
- [ ] `manage_template info`: variables table and `--answers` skeleton.
- [ ] `stack_backup` (csm.sh:1029): umask 077 when `.csm-template` lists secrets or `.secrets/` exists.
- [ ] `_tmpl_lint`:
  - the `template.conf` grammar passes;
  - manifest row and `template.conf` agree;
  - every reference is a built-in, declared, or defaulted;
  - every declared variable is used;
  - a secret has no literal default;
  - no `.env` beside a `template.conf`.

Docs and repo:
- [ ] README "Writing a template" and Secrets (prefer the prompt, `--answers` or `--set-file`; argv is visible in `ps`).
- [ ] Templates repo: `template.conf` for every template; add vaultwarden, `AUTHORING.md`, `_skel/`, `_tests/<name>.answers`.
- [ ] VERSION → 1.9.0.

Acceptance:
- `t_meta_golden`: `tm info` equals golden.
- `t_meta_hostile`, all rejected with the canary absent and no control byte in output:
  - `[var PATH]`, `[var x$(touch $CANARY)]`;
  - values with backticks, ESC or CRLF;
  - a 2 MB line, 500 sections, an unknown section;
  - `format = 2`, `format = a[$(…)]`, `gen = alnum:a[$(…)]`.
- `t_resolve_precedence`.
- `t_required_missing`: non-terminal run exits listing names, tree unchanged.
- `t_types`: accept/reject table including `--set PORT='a[$(…)]'` and `0080`.
- `t_stdin_untouched`: `while read s; do csm tm new t "$s"; done < names` processes every line.
- `t_prompt` (sourced override, here-string input).
- `t_gen`: length and charset correct, two runs differ, value absent from stdout, stderr, `--debug` output, the stub argv log and `.csm-template`.
- `t_set_secret_refused`, `t_dry_run_masks`, `t_shared_value`, `t_gitignore`, `t_backup_mode`.
- `t_answers_skeleton`: the skeleton round-trips through `--answers`.
- `t_legacy_same`: a template without `template.conf` behaves as in Phase 2.

Risks:
- Type charsets may reject a real value; the user edits `.env` afterwards.
- A secret in `.env` is group-readable on system installs.

#### Phase 4 — Verified multi-file templates (v1.10.0)

Goal: scope variants, config files, pre-created directories and file secrets, fetched against a checksum list (template format 2).

```bash
csm tm fetch traefik                 # every file in SHA256SUMS, verified, swapped in atomically
csm tm new traefik proxy --swarm
#   compose.swarm.yml -> compose.yml
#   files/config/dynamic.yml -> config/dynamic.yml   (rendered: __CSM_DOMAIN__)
#   dirs: appdata/logs      private_dirs: certs (700)
#   DB_PASSWORD -> .secrets/db_password (600)
csm tm index . [--check]             # author: regenerate */SHA256SUMS and manifest
```

csm.sh:
- [ ] `_tmpl_format_max=2`. `_tmpl_meta_load` accepts `dirs`, `private_dirs`, `render` and the variable key `target`.
- [ ] `_tmpl_sums_parse <file>`:
  - lines match `^[0-9a-f]{64}  <relpath>$`, sorted, no duplicates, at most 64;
  - paths are the fixed names, the two variant names, or `files/<seg>(/<seg>)*`.
- [ ] `_tmpl_fetch`, sums path:
  1. Fetch and parse the sums.
  2. Fetch each file into the stage and verify it.
  3. Retry once after re-fetching the sums.
  4. Swap, and record `verified=yes`.
  - A mismatch says "retry later or pin", never "tampering".
  - A template that once had sums and now lacks them is refused without `--allow-unverified`.
  - Total size is capped at 2 MiB per template.
- [ ] `_tmpl_dest_ok <relpath>`, case-insensitive. Rejects:
  - `compose.y*ml`, `compose.*.y*ml`, `docker-compose*`, `podman-compose*`, `*-compose.y*ml`. `_find_compose_file` prefers `compose.yaml`, csm.sh:698.
  - `*.sh` at any depth. `_apply_standard_perms` sets them 770, csm.sh:537.
  - Any dot-name.
- [ ] `_tmpl_pick_compose <dir> <scope>`.
- [ ] `_tmpl_copy_files`: from the snapshot only, regular files, mode 660, or 600 inside a `private_dirs` path.
- [ ] `_tmpl_render_file <src> <dest>`:
  - only files named in `render`, text, at most 256 KiB;
  - the token set is built-ins plus declared non-secret variables;
  - an unknown token fails closed with `file:line`, and nothing is created.
- [ ] `_tmpl_secret_write`: rejects an empty value before calling `_safe_secret` (its `cat` fallback at csm.sh:1404-1408 would block), and never overwrites.
- [ ] `_tmpl_index_build <dir> [--check]` and the `index` action: deterministic output under `LC_ALL=C`.
- [ ] Plan/apply: `dirs` (tier mode), `private_dirs` (700, under `appdata/` or `certs`), WARN when a `port` value is below 1024 on rootless podman.
- [ ] `_tmpl_lint`:
  - sums are current;
  - variants reference the same variables;
  - `container_name`, `restart:` and relative binds are flagged in swarm variants;
  - no compose file in `render`;
  - render files end with a newline and leave no token when rendered with defaults;
  - reserved destinations.

Docs and repo:
- [ ] README: variants, `files/`, `dirs`, rendering, and the swarm rule below.
- [ ] Templates repo: `SHA256SUMS` everywhere; traefik swarm variant and config files; add homepage, forgejo, dozzle, adguardhome; CI adds `csm tm index . --check`.
- [ ] VERSION → 1.10.0.

Acceptance:
- `t_sums_hostile` (`../../x`, `/etc/x`, `a//b`, dot-names, 65 lines, short hashes): rejected, canary untouched.
- `t_digest_chain`: a byte flipped after indexing fails the fetch and leaves the previous cache byte-identical.
- `t_torn_read`: sums from revision A with files from revision B are detected.
- `t_allow_unverified`, `t_variant_pick`, `t_files_golden`.
- `t_files_hostile`: `files/compose.yaml`, `files/Compose.YAML`, `files/compose.override.yml`, `files/x/run.sh`, `files/.ssh/k` are rejected by lint and by the client.
- `t_render`: values with `&`, `\` and `/` are literal; NUL is refused; a nested token in a value is rejected; an unknown token leaves no stack.
- `t_dirs_modes` (user tier and simulated system tier).
- `t_secret_file`: 600 in a 700 dir, absent from `.env`, existing file kept.
- `t_index_tool`: deterministic; `--check` fails after an edit.
- `t_lock`: a held `.lock.d` makes a second fetch exit cleanly.
- `t_legacy_same`: `repo-legacy` output equals the Phase 3 golden.

Risks:
- Swarm tasks may run on other nodes (swarm.yml:21 pins to workers), where `files/` and `dirs` do not exist. Swarm variants should deliver config through `configs:`/`secrets:` `file:` entries.
- `docker compose config` does not validate the stack-deploy schema.
- Variants duplicate content; the parity lint limits drift.

#### Phase 5 — Freshness, pins and lifecycle (v1.11.0)

Goal: implement the reserved interval, define offline behaviour, pin to an immutable ref, and connect stacks back to their template.

```bash
csm tm list                    # cached manifest if younger than CSM_TEMPLATE_UPDATE_INTERVAL days; footer shows source and age
csm tm list --refresh
csm tm --offline new whoami w  # or CSM_OFFLINE=1: never calls curl
csm tm fetch --all             # pre-seed for offline use
csm tm diff traefik            # previous cached generation against current
csm recreate vault             # re-creates from the template recorded in .csm-template
# user.conf: CSM_TEMPLATE_BRANCH="commit:<40-hex>"   or   "tag:2026.12.0"
```

csm.sh:
- [ ] `_tmpl_interval`: `CSM_TEMPLATE_UPDATE_INTERVAL` must match `^(0|[1-9][0-9]{0,3})$`, else 7 with a WARN. csm.sh assigns it unchecked at line 491; only the installer validates (install-csm.sh:583-586).
- [ ] `_tmpl_manifest_fresh`:
  - `${csm_templates}/.manifest.stamp` holds `epoch source-id`, written with `printf '%(%s)T'`.
  - Each field is regex-checked before arithmetic.
  - A source change invalidates it.
  - A failed refresh falls back to the cache with a WARN stating its age, and is not retried for an hour.
- [ ] `_tmpl_offline`. With it set, `fetch` and `update` exit clearly; everything else works from the cache.
- [ ] `_tmpl_ref`: parses `tag:` and `commit:` (40 hex only).
- [ ] `_template_url` (2134-2163): validate owner, repo and ref (unvalidated at 2136); codeberg uses `raw/branch|tag|commit` (hardcoded `raw/branch/` at 2151).
- [ ] `_tmpl_sync_manifest`: modes `auto|force|never`.
- [ ] `manage_template`:
  - `--offline` and `--refresh`;
  - `fetch --all`;
  - `diff` (`diff -ru` when present, else a changed-file list; output sanitized);
  - `list` footer.
- [ ] `stack_recreate` (1061-1070): read `.csm-template` and the template block before delete; reuse non-secret answers as defaults; WARN when the cached digest differs.
- [ ] `show_info` (2400): template source and manifest age.

Docs and repo:
- [ ] README.md:380 drops "Reserved for future use"; add a pinning guide stating that tags are mutable and what each integrity layer does and does not stop.
- [ ] Templates repo: release tags `YYYY.MM.N`.
- [ ] VERSION → 1.11.0.

Acceptance:
- `t_ttl`: a stamp 8 days old logs one manifest request; 2 days old logs none; interval `0` always requests; `--refresh` forces; `abc` and `a[$(…)]` become 7 with the canary absent.
- `t_stamp_hostile`: a crafted stamp is ignored.
- `t_offline`: stub down means cache plus WARN; an uncached `new` exits clearly; with `--offline` the curl log is empty.
- `t_url_refs`: three forges × branch, tag, commit; `commit:../x`, short hashes and `a b` are rejected.
- `t_source_switch`, `t_diff`, `t_recreate_template`, `t_dry_run_update`.

Risks:
- Codeberg tag and commit raw paths must be verified live once.
- With 7 persisted, `tm list` stops contacting the forge on every call; the footer and `--refresh` make that visible.

#### Templates repo spec

**Layout.** Names starting with `_` or `.` fail the allowlist at csm.sh:672 and can never be fetched as templates.
```
csm_templates/
├── README.md  AUTHORING.md  LICENSE
├── manifest               hand-written until Phase 4, then generated by `csm tm index .`
├── csm.lock               core commit and sha256 of the csm.sh that CI runs
├── .gitlab-ci.yml
├── _skel/                 starter template for authors
├── _tests/<name>.answers  CI answers
└── <name>/
    ├── compose.yml        required; default variant; every non-built-in reference has :- or :?
    ├── compose.local.yml  optional (format 2); used instead for local scope
    ├── compose.swarm.yml  optional (format 2); used instead for swarm scope
    ├── template.conf      required in the catalog from Phase 3
    ├── README.md          shown by `tm info`; never copied into a stack
    ├── files/...          optional (format 2); copied to <stack>/...
    └── SHA256SUMS         generated (Phase 4); every other file in the directory, sorted
```
Limits: 64 files per template, 256 KiB per file, 2 MiB per template, depth 6, text only. `manifest`, `template.conf` and `SHA256SUMS` are printable ASCII.

**`manifest` (frozen).**
```
line        = blank | "#" comment | name [ "|" scope [ "|" description ] ]
name        = [A-Za-z0-9][A-Za-z0-9_.-]{0,63}      ; catalog style: lowercase, digits, "-"
scope       = "local" | "swarm" | "any"             ; empty or unknown = any
description = printable text to end of line, <= 100 characters, no "|" when generated
```

**`template.conf`.**
```
line    = blank | "#" text | "[var " NAME "]" | key "=" value
NAME    = [A-Z][A-Z0-9_]{0,63}        ; not reserved (K2), not a built-in
key     = [a-z][a-z0-9_]*             ; allowlisted per context
value   = rest of line, trimmed; one enclosing pair of double quotes removed;
          no escapes, no continuation, no expansion
limits  = file <= 64 KiB, line <= 2048 bytes, <= 64 sections; first key is "format"
```

| Header key | Format | Value |
|---|---|---|
| `format` | 1 | integer; the lowest level covering what the template uses |
| `name` | 1 | must equal the directory name |
| `version` | 1 | `N.N.N` |
| `description` | 1 | text, at most 100 characters |
| `scopes` | 1 | `local`, `swarm`, or `local swarm`; must agree with the manifest row |
| `url` | 1 | upstream `https://` link, display only |
| `note` | 1 | line printed after create; repeatable |
| `dirs`, `private_dirs` | 2 | relative paths created in the stack (tier mode / 700) |
| `render` | 2 | paths under `files/` that get the token pass |

| Variable key | Format | Value |
|---|---|---|
| `type` | 1 | `string` `int` `port` `bool` `choice` `host` `email` `path` |
| `default` | 1 | literal; composition belongs in compose (`${A}.${DOMAIN}`) |
| `from` | 1 | a built-in name whose value is the default |
| `prompt`, `help` | 1 | question text (absent means never asked); one help line |
| `required`, `secret`, `shared` | 1 | `yes` / `no` |
| `gen` | 1 | `alnum:N` (24-128) or `hex:N` (32-128) |
| `choices` | 1 | space-separated words for `choice` |
| `target` | 2 | `env` (default) or `file` (needs `secret = yes`) |

Example (`forgejo/template.conf`, with the matching compose fragment):
```ini
format       = 2
name         = forgejo
version      = 1.0.0
description  = Forgejo git forge with PostgreSQL
scopes       = local swarm
dirs         = appdata/forgejo appdata/postgres
note         = The first account registered becomes the administrator.

[var APP_SUBDOMAIN]
type     = host
from     = STACK_SLUG
prompt   = Subdomain under your base domain

[var FORGEJO_SSH_PORT]
type     = port
default  = 2222
prompt   = Host port for git over SSH

[var DB_PASSWORD]
type     = string
secret   = yes
gen      = alnum:32
target   = file
```
```yaml
networks:
  edge:    { external: true, name: "${NET_EXTERNAL:-external_edge}" }
  backend: { external: true, name: "${NET_INTERNAL:-internal_only}" }
secrets:
  db_password: { file: ./.secrets/db_password }
services:
  app:
    environment: { USER_UID: "${PUID:-1000}", USER_GID: "${PGID:-1000}", TZ: "${TZ:-Etc/UTC}" }
    ports: ["${FORGEJO_SSH_PORT:-2222}:22"]
    labels:
      - traefik.http.routers.${STACK_SLUG:?needs csm 1.8 or later}.rule=Host(`${APP_SUBDOMAIN}.${DOMAIN}`)
```

**Starter templates.**

| Template | Scopes | Arrives | What it exercises |
|---|---|---|---|
| whoami | any | Phase 1 | built-ins only; smoke test |
| traefik | local, swarm | Phase 1 (local), Phase 4 (swarm, files) | `RUNTIME_SOCKET`, `private_dirs = certs`, rendered config, shared `ACME_EMAIL` |
| uptime-kuma | any | Phase 1 | single stateful service, a `port` variable |
| vaultwarden | local, swarm | Phase 3 | generated admin token in `.env`, `host` prompt |
| homepage | local, swarm | Phase 4 | socket mount, config files, the `homepage.*` labels the scaffolds emit (local.yml:29-35) |
| forgejo | local, swarm | Phase 4 | two services, internal network, file secret |
| dozzle | local, swarm | Phase 4 | `deploy.mode: global` swarm variant |
| adguardhome | local | Phase 4 | ports below 1024, single-scope enforcement |

Each grammar level is treated as frozen only after three real templates use it.

**CI.**
1. Gating, no runtime:
   - Fetch `csm.sh` at the commit in `csm.lock` and verify its sha256.
   - Run `USER=ci HOME=$PWD/.home CSM_DIR=$PWD/.stacks CSM_UID=$(id -u) bash csm.sh tm lint .`, and from Phase 4 `tm index . --check`.
   - Check that `git ls-files -s` shows only mode `100644` and no symlinks.
2. Non-gating at first, docker CLI image without a daemon:
   - Instantiate every template × scope from the `dir:` source with `--defaults --answers _tests/<name>.answers`.
   - Run `docker compose -f compose.yml --env-file .env config -q` on local results.
   - Run `docker stack config` on swarm results if it works daemonless (to be verified).
3. Protected default branch, secret detection, release tags.

#### Non-goals

- Conditionals, loops, includes or inline defaults in the token language; parsing or rewriting YAML.
- Hooks or scripts run from a template; executable or dot-named payload files; chown to container UIDs.
- Archive or git transport; several template sources at once; cross-forge fallback.
- Signatures, a digest approval lock, a root index with serial, tar import/export.
- Upgrading an existing stack to a newer template version (`tm diff` only).
- `docker secret create` during instantiate; secret rotation.
- Port-conflict detection at create; background or cron refresh.
- Separate `tm render`, `tm verify`, `tm approve`, `tm status`, `csm env check` actions (covered by `--dry-run`, `tm fetch`, the summary, and the `list` footer).
- New `user.conf` keys.
- Fixing existing-behaviour defects beyond gates G1-G3; the ones left open by the 1.6.1 review are listed under "Deferred from the v1.6.1 review".

Later, if wanted: a root index (version column for uncached templates), optional `ssh-keygen -Y verify`, a busybox test lane, an SELinux bind-label built-in.

#### Open questions for the owner

1. Is one `DOMAIN` enough? The scaffolds use `whoami.lan.${var_domain}` (local.yml:26), which suggests a LAN/public split.
2. May catalog templates assume Traefik with entrypoint `websecure` and resolver `letsencrypt` (local.yml:23-25), or should those be variables?
3. Is the swarm multi-node without shared storage? This decides whether swarm variants may bind-mount from the stack directory.
4. What should `PUID` be under rootless podman?
5. Which Docker and Podman versions are the floor, and which provider sits behind `podman compose`?
6. Will the core repo get release tags? Without them templates-repo CI pins `csm.sh` by commit.
7. Do QNAP/Ugreen hosts have `sha256sum`, util-linux `column` and GNU `mv`?
8. Image policy for starter templates: pinned tags, or `:latest` as the scaffolds use?
9. Should the built-in `local.yml`/`swarm.yml` scaffold eventually become the `whoami` template?

#### Rejected alternatives

- CSM token engine rewriting compose: needs escaping rules for YAML and re-rendering on every change.
- `{{name}}` or `@@NAME@@` tokens: collide with Go templates, or cannot start a YAML plain scalar.
- `CSM_*` names in stack `.env`: collide with `user.conf` keys and get exported into csm's process on swarm.
- Positional pipe records for `template.conf`: cannot grow without a format bump per attribute.
- Extra fields on manifest lines: leak into DESCRIPTION on 1.6.x (csm.sh:2225).
- Root index v2 with serial: a second grammar and an unauthenticated counter for a small catalog.
- Tarball transport: untrusted tar extraction and three archive URL shapes.
- Signatures now: need tools and key distribution outside the constraints.
- Digest approval lock: breaks unattended `tm new` and lives in a group-writable cache.
- `--force` as approval: it means "skip confirmation prompts" (csm.sh:2730) and is stripped from anywhere (csm.sh:2765).
- Prompts reading non-terminal stdin: they consume the caller's loop input.
- File secrets by default: unreadable to non-root containers, and many images lack `_FILE` support.
- `docker secret create` at create time: swarm-only and touches the runtime.
- Per-file `[file]`/`[dir]` sections: duplicate what `SHA256SUMS` already lists.
- New `user.conf` keys for the directory source, pins and domain: four-place installer changes that cannot be tested offline.
- Variant-only templates without `compose.yml`: break the three cache checks and legacy clients.
- A minimum-csm-version key: `csm_version` is `unknown` outside an install.
- bats-based tests: not installed; the plain-bash runner needs nothing.

### Deferred from the v1.6.1 review

Verified findings that 1.6.1 leaves in place, with the reason. None blocks the
roadmap; the ones marked with a phase are resolved by it.

- [ ] **System-tier trust model.** `csm.sh` (770) and `.configs` are writable by
  the runtime group, while root runs `csm` through `/usr/local/bin/csm` and
  `sudo`; the root-owned `user.conf` lock can be bypassed, and `sudo csm fp`
  re-opens it to the group. Self-update also runs `CSM_REPO_PATH/install-csm.sh`
  through sudo with no ownership check. Needs a decision on what the runtime
  group is trusted to do before any code changes.
- [ ] **Named volumes on delete/purge.** Both keep named volumes (the prompts
  say so since 1.6.1). Decide whether `purge` should remove them.
- [ ] **Swarm `up`/`update` without `--prune`.** Services removed from the
  compose file keep running, unlike local `up --remove-orphans`.
- [ ] **`--wait` on Swarm prints nothing until it returns**: `_swarm_deploy`
  buffers the deploy output to scan it for the immutable-field hint.
- [ ] **Static env scaffolds** (`PUID`, `PGID`, `STACKS_DIR` do not reflect the
  install). Roadmap Phase 2.
- [ ] **Template cache staleness**: a re-fetch never removes an optional file
  deleted upstream, and `tm show` always prints the remote copy instead of the
  cached one `tm new` will use. Roadmap Phase 1.
- [ ] **`tm new` ignores the manifest scope column.** Roadmap Phase 1.
- [ ] **Self-update source trust**: a fork pinned on GitLab or Codeberg falls
  back to the upstream GitHub owner when its source is unreachable, and
  downloads are checked only with `bash -n`.
- [ ] **Installer treats any `docker` binary as a working engine** (a
  podman-docker shim, or a CLI without a daemon).
- [ ] **Colour is decided from stdout's TTY state** while log lines go to
  stderr, so a redirected stderr still receives ANSI escapes (both scripts).
- [ ] **`_log EXIT` depends on the TERM trap**: started with SIGTERM ignored,
  a fatal guard inside `$(...)` does not stop the script.
- [ ] **`CSM_VOL_IMAGE` works only as an environment variable**; in `user.conf`
  it is reported as an unknown key.
- [ ] **Permission-fix edge cases**: `chmod 700 <target>/.secrets` follows a
  symlinked `.secrets`, and `_ensure_perms` reports success without re-reading
  the mode.
- [ ] **Installer path handling**: `_write_conf` chooses the root lock from the
  unresolved path spelling, `_setup_symlinks` splits `link:target` on different
  colons, and `_link_sm` only looks for another `sm` in its own directory.
- [ ] **macOS/BSD**: `_get_mode` returns the full `st_mode`, so mode checks
  never match there.
- [ ] **`install-csm.sh` can be sourced by accident**: its guard only checks
  that the shell is bash.
- [ ] **License header**: `csm.sh` says "License: MIT"; `LICENSE` and the README
  say BSD 3-Clause.

## Done

- **Templates feature** — `csm templates` (`manage_template` in `csm.sh`) lists,
  shows, fetches, and scaffolds new stacks from app-stack templates pulled over
  HTTPS from the configured source (gitlab/codeberg/github).
  - Uses the **store-primitives** method: `user.conf` holds only the safe
    primitives (`CSM_TEMPLATE_SOURCE`, `CSM_TEMPLATE_BRANCH`,
    `CSM_TEMPLATE_REPO_NAME`, `CSM_TEMPLATE_*_OWNER`); full repo/raw URLs are
    derived in code via `csm.sh:_template_url <source> <web|raw>`.
  - Do **not** reintroduce `CSM_TEMPLATE_*_URL` / `*_RAW` config keys with
    deferred `${...}` expansion — those required sourcing the config as shell
    (a root code-execution vector) and were removed for that reason. Extend
    `_template_url` instead if new sources/paths are needed.
