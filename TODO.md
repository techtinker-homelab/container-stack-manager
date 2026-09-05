# CSM To-Do

## Planned

_(nothing queued)_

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
