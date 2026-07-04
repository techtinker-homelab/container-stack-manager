# CSM To-Do

## Planned

- **Templates feature** — implement the `csm templates` command (currently a
  stub in `csm.sh:manage_template`) to list/fetch/run app-stack templates from
  the configured source (gitlab/codeberg/github).
  - Use the **store-primitives** method already put in place: `user.conf` holds
    only the safe primitives (`CSM_TEMPLATE_SOURCE`, `CSM_TEMPLATE_BRANCH`,
    `CSM_TEMPLATE_REPO_NAME`, `CSM_TEMPLATE_*_OWNER`); full repo/raw URLs are
    derived in code via `csm.sh:_template_url <source> <web|raw>`.
  - Do **not** reintroduce `CSM_TEMPLATE_*_URL` / `*_RAW` config keys with
    deferred `${...}` expansion — those required sourcing the config as shell
    (a root code-execution vector) and were removed for that reason. Extend
    `_template_url` instead if new sources/paths are needed.
