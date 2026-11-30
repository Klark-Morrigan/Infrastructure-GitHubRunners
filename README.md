# Infrastructure-GitHubRunners

Registers and deregisters self-hosted GitHub Actions runners on Ubuntu VMs
provisioned by
[Infrastructure-Vm-Provisioner](https://github.com/Klark-Morrigan/Infrastructure-Vm-Provisioner).

## Index

- [Requirements](#requirements)
- [Prerequisites](#prerequisites)
- [Docker socket access for runner users](#docker-socket-access-for-runner-users)
- [Environment variables in workflow jobs](#environment-variables-in-workflow-jobs)
- [Quick start](#quick-start)
- [Live runner dashboard](#live-runner-dashboard)
  - [How it relates to runner-status.sh](#how-it-relates-to-runner-statussh)
  - [Rate limit](#rate-limit)
- [Config schema](#config-schema)
- [Token requirements](#token-requirements)
- [Multi-repo and multi-purpose runners](#multi-repo-and-multi-purpose-runners)
- [Idempotency](#idempotency)
- [Deregistration](#deregistration)
- [Timing instrumentation (E2E opt-in)](#timing-instrumentation-e2e-opt-in)
- [Ansible runner flow (Common-Ansible substrate)](#ansible-runner-flow-common-ansible-substrate)
  - [Layout](#layout)
  - [Consuming Common-Ansible](#consuming-common-ansible)
  - [Reading the runner status report](#reading-the-runner-status-report)
    - [Failed GitHub queries](#failed-github-queries)
    - [Egress verdicts](#egress-verdicts)
  - [Reaching the substrate host file server](#reaching-the-substrate-host-file-server)
- [CI and linting](#ci-and-linting)
- [Repo structure](#repo-structure)

---

## Requirements

PowerShell 7+ (`pwsh`).

---

## Prerequisites

- Windows host with Hyper-V and PowerShell 7+.
- `Common.PowerShell` >= `9.3.0` installed from PSGallery (auto-installed by
  the shared module bootstrap; supplies the phase-timing shims the
  orchestrators use, see [Timing instrumentation](#timing-instrumentation-e2e-opt-in)).
- VMs provisioned by **Infrastructure-Vm-Provisioner** and reachable.
- A deploy user and a runner service user created on each VM by
  **Infrastructure-Vm-Users** before running this script (named in the
  config as `deployUsername` and `runnerUsername` respectively; for example
  `u-runner-deploy` and `u-actions-runner`).
  - Deploy user: SSH-accessible; sudoers scoped to runner operations only.
  - Runner service user: no-login; owns and runs the runner process.
- `setup-secrets.ps1` run at least once on this machine to store runner config
  in the local vault.
- Deploy passwords for `u-runner-deploy` stored in the **VmUsers** vault by
  Infrastructure-Vm-Users — this repo reads them at runtime and never stores
  them itself.

---

## Docker socket access for runner users

Runners that execute container-based CI - the Common-Automation lint
composites (`actionlint`, `yamllint`, `ansible-lint`, ...) all run their
linters inside Docker - need the runner service user to reach
`/var/run/docker.sock`. That access comes from membership in the `docker`
OS group, and the grant is split across three repos on purpose:

| Repo | Owns |
|---|---|
| **Infrastructure-Vm-Provisioner** | Installs the Docker daemon; the `docker` group is created as a side effect. Does **not** set membership. |
| **Infrastructure-Vm-Users** | **Single authority for group membership.** Its `users` role sets each user's supplementary `groups` with `append: false`, so that config is the complete, authoritative set. |
| **Infrastructure-GitHubRunners** (this repo) | **Validates**, never grants. |

Because Vm-Users reconciles supplementary groups with `append: false`, a
membership added anywhere else is stripped on its next run. So the durable
grant is a `docker` entry in the runner user's supplementary `groups` in
the **VmUsersConfig** for that VM - for example:

```jsonc
{
  "vmName": "ubuntu-01-ci",
  "users": [
    {
      "username": "u-actions-runner",   // must match runnerUsername here
      "shell":    "/usr/sbin/nologin",
      "homeDir":  "/home/u-actions-runner",
      "groups":   ["docker"]            // supplementary; grants socket access
    }
  ]
}
```

This repo's `register-runners` play fails fast, before touching GitHub,
when a runner user on a docker-capable host is missing from the `docker`
group (see
[`playbooks/tasks/_assert-docker-socket-access.yml`](hyper-v/ubuntu/Ansible/playbooks/tasks/_assert-docker-socket-access.yml)).
The check is skipped on hosts with no `docker` group (docker not
installed). This closes a silent-drift gap: `GitHubRunnersConfig` and
`VmUsersConfig` are separate secrets keyed independently by `vmName`, so a
runner can be added without granting it docker access - which otherwise
surfaces only as an opaque `permission denied ... /var/run/docker.sock`
mid-CI, not at registration.

---

## Environment variables in workflow jobs

A workflow job that needs a machine-specific path - where a game's install
root lives, where a shared toolchain was staged - reads it from an
environment variable the VM declares. Getting one there is split across two
repos, for the same reason docker group membership is:

| Repo | Owns |
|---|---|
| **Infrastructure-Vm-Provisioner** | **Single authority for the value.** Its `provision-env` flow writes the VM's declared `envVars` into a managed block in `/etc/environment`. |
| **Infrastructure-GitHubRunners** (this repo) | **Delivers**, never declares. Points each runner unit at that file and restarts a unit whose environment has since changed. |

Declare the variable beside the files it describes, in the
**VmProvisionerConfig** for that VM:

```jsonc
{
  "vmName": "ubuntu-02-ci",
  "envVars": {
    "blockName": "ci-jars",
    "entries": [
      { "name": "STARSECTOR_HOME", "value": "/opt/ci-jars/starsector" }
    ]
  }
}
```

The delivery half is not optional plumbing. `/etc/environment` is parsed by
PAM's `pam_env`, for **login sessions only** - a systemd system service
never reads it, and actions/runner's `svc.sh install` generates a unit with
no `EnvironmentFile=`. Declaring the variable and stopping there produces a
misleading success: SSH in and `echo $STARSECTOR_HOME` prints the right
path while CI keeps failing with a byte-identical error. This repo's
[`runner_service`](hyper-v/ubuntu/Ansible/roles/runner_service/README.md)
role closes that with a systemd drop-in, and - because `EnvironmentFile` is
read only at unit **start** - restarts a runner whose recorded checksum of
`/etc/environment` no longer matches. Without that, the first CI run after
an env edit is silently stale.

`/etc/environment` is world-readable and flows into every job on the host,
so **nothing secret belongs in a VM's `envVars`**. Secrets stay in GitHub
Actions secrets, which are masked in logs; these values are not.

---

## Quick start

```powershell
# 1. Store runner config in the local vault (once per machine).
#    setup-secrets.ps1 is shared - both this PowerShell flow and the Ansible
#    flow read the vault it writes.
.\hyper-v\ubuntu\shared\setup-secrets.ps1 -ConfigFile C:\private\runners-config.json

# 2. Register runners on all reachable VMs.
.\hyper-v\ubuntu\PowerShell\register-runners.ps1

# 3. Deregister runners from all reachable VMs.
.\hyper-v\ubuntu\PowerShell\deregister-runners.ps1
```

Both scripts prompt for a GitHub token at startup. The token is held in
memory only and is never written to disk or logged.

---

## Live runner dashboard

`hyper-v\ubuntu\shared\runner-dashboard.ps1` is a read-only board that
repaints on a timer: a row per registered runner (online / offline / busy,
plus the workflow, job, step and elapsed time when it is working), the jobs
queued against this fleet's labels, and any repository that could not be
polled.

```powershell
.\hyper-v\ubuntu\shared\runner-dashboard.ps1 -SecretSuffix Production

# Slower refresh, or a single frame for a scripted check.
.\hyper-v\ubuntu\shared\runner-dashboard.ps1 -SecretSuffix Production -RefreshSeconds 30
.\hyper-v\ubuntu\shared\runner-dashboard.ps1 -SecretSuffix Production -Once
```

`Q` quits, `R` refreshes immediately, `Ctrl+C` exits.

Which repositories it polls is derived from the `GitHubRunnersConfig-<Suffix>`
vault entry, collapsed to distinct `owner/repo`. Registering a runner on a new
repository via `setup-secrets.ps1` is therefore all it takes for that repo to
appear on the board - there is no second list to maintain.

### How it relates to `runner-status.sh`

The two answer different questions and neither replaces the other:

| | `runner-status.sh` | `runner-dashboard.ps1` |
|---|---|---|
| Transport | SSH into every VM + GitHub API | GitHub API only |
| Answers | Is each runner *healthy* (systemd unit active, GitHub sees it, VM has egress) | What is each runner *doing* right now |
| Shape | One-shot report | Repaints every few seconds |
| Cost | Minutes, one SSH session per VM | Seconds, no VM contact |

Reach for `runner-status.sh` when a runner is down and you need to know why
(see [Reading the runner status report](#reading-the-runner-status-report));
reach for the dashboard when you want to watch work flow through the fleet.

### Rate limit

The GitHub budget is 5000 requests/hour for a PAT. A tick costs two
conditional list calls per repository plus one live call per active workflow
run. The conditional calls answer `304 Not Modified` whenever nothing changed
and 304s are not charged, so a quiet fleet costs almost nothing. The remaining
budget is shown in the header on every frame, and `-RefreshSeconds` has a
floor of 5 for the same reason.

The token is resolved from `-Token`, then `GH_TOKEN`, then an interactive
prompt, and is held in memory only - it is never written to disk, logged, or
passed on a command line.

---

## Config schema

Store as a JSON array in the file passed to `setup-secrets.ps1`.
One entry = one runner process. Multiple entries with the same `vmName`
are valid and expected (see [Multi-repo and multi-purpose runners](#multi-repo-and-multi-purpose-runners)).

```jsonc
[
  {
    "vmName":         "ubuntu-01-ci",       // must match VmProvisionerConfig
    "ipAddress":      "192.168.1.101",
    "deployUsername": "u-runner-deploy",    // SSH user for deploy operations
    "runnerUsername": "u-actions-runner",   // service user that owns runner files
    "githubUrl":      "https://github.com/user/repo-a",
    "runnerName":     "ubuntu-01-ci",       // unique name shown in GitHub UI
    "runnerLabels":   ["self-hosted", "ubuntu", "x64"]
  }
]
```

`deployPassword` is intentionally absent. It is read from the **VmUsers**
vault at runtime — Infrastructure-Vm-Users is the single source of truth for
deploy credentials. Never add passwords to this file.

---

## Token requirements

The token is prompted at runtime and never stored.

A classic personal access token needs the `repo` scope, for public and private repositories alike,
and its owner needs admin access to each repository.
GitHub documents no narrower scope for its runner endpoints: `public_repo` is not listed for any of them.

A fine-grained personal access token needs the repository permission "Administration" on each repository.
Read access covers the status check.
Registering and removing runners need write access,
since they mint registration and removal tokens and delete runners.

The token is used to:

- resolve the latest runner version via the GitHub Releases API,
- check existing runner registration via the GitHub Runners API,
- fetch short-lived registration and removal tokens,
- delete runners directly via the GitHub API (deregistration force mode).

---

## Multi-repo and multi-purpose runners

GitHub repo-level runners are bound 1:1 to a single repo (no org-level
runners). To cover multiple repos on one VM, add one entry per repo.

The recommended pattern is two runner purposes per VM:

| Purpose | Labels | Targeted by |
|---|---|---|
| General CI | `self-hosted`, `ubuntu`, `x64` | Build, test, lint workflows |
| Infra/deploy | `self-hosted`, `ubuntu`, `x64`, `infra` | Provisioning, SSH-based deploy |

Keeping infra workflows on a dedicated runner is a security boundary: a
compromised job on the general runner cannot access secrets vaults or SSH
credentials that infra workflows use. Workflows opt in via
`runs-on: [self-hosted, infra]`.

Example config for one VM covering two repos with dedicated infra runners:

```jsonc
[
  { "vmName": "ubuntu-01-ci", ..., "githubUrl": "https://github.com/user/repo-a",
    "runnerName": "ubuntu-01-ci",       "runnerLabels": ["self-hosted","ubuntu","x64"] },
  { "vmName": "ubuntu-01-ci", ..., "githubUrl": "https://github.com/user/repo-a",
    "runnerName": "ubuntu-01-ci-infra", "runnerLabels": ["self-hosted","ubuntu","x64","infra"] },
  { "vmName": "ubuntu-01-ci", ..., "githubUrl": "https://github.com/user/repo-b",
    "runnerName": "ubuntu-01-ci-repo-b","runnerLabels": ["self-hosted","ubuntu","x64"] }
]
```

---

## Idempotency

Re-running `register-runners.ps1` is safe:

- The runner tarball is downloaded once per version and cached at
  `/home/{runnerUsername}/cache/`. Subsequent runs skip the download.
- Runner directories (`/opt/runners/{runnerName}/`) are only extracted if
  absent.
- Runners already registered on GitHub with an active systemd service are
  detected and skipped.
- Runners registered but with a stopped service are restarted without
  re-registering.
- Runners not registered at all go through full registration, service
  install, and start.
- A runner is restarted when `/etc/environment` has changed since it last
  started (see
  [Environment variables in workflow jobs](#environment-variables-in-workflow-jobs)).
  This is the one case where a re-run deliberately interrupts a healthy
  runner: the alternative is a job silently using the old value. It is
  decided per runner, so registering a new runner never disturbs the ones
  already serving.

---

## Deregistration

`deregister-runners.ps1` reads the same vault config as registration and
cleanly removes each runner from both GitHub and the VM.

```powershell
# Normal mode - VM must be reachable.
.\hyper-v\ubuntu\PowerShell\deregister-runners.ps1

# Force mode - removes GitHub registrations even when the VM is unreachable.
.\hyper-v\ubuntu\PowerShell\deregister-runners.ps1 -Force
```

The token needs the same scope as for registration:
see [Token requirements](#token-requirements).

### Unreachable VM behaviour

| Mode | VM unreachable | Runner on GitHub | Outcome |
|---|---|---|---|
| Normal | Yes | Yes | Reported as error at end of run |
| Normal | Yes | No | Logged and skipped |
| Force | Yes | Yes | Deleted via GitHub API; no VM-side cleanup |
| Force | Yes | No | Logged and skipped |

### Per-runner cleanup sequence (reachable VMs)

1. Stop and uninstall the systemd service if present.
2. Deregister from GitHub via `config.sh remove` if the runner is registered.
3. Delete the runner directory to ensure the next registration starts clean.

Re-running `deregister-runners.ps1` is safe: resources already removed on
GitHub (404) are treated as success, stopped services and absent unit files
are silently skipped, and absent runner directories are ignored.

---

## Timing instrumentation (E2E opt-in)

Both entry scripts time their stages through the `Common.PowerShell`
phase-timing shims and can hand the resulting tree to a parent process for a
whole-run breakdown. The shared opening stage (read configs + resolve router IP)
and the timing export live once in the shared `Invoke-RunnerReconcileRun`
orchestrator; each entry script supplies only its operation-specific stages.
Registration times four stages - read configs + resolve router IP, match + probe
reachable VMs, resolve + prefetch runner tarball, and install + register runners;
deregistration times three (it has no tarball prefetch) - read configs + resolve
router IP, match + probe reachable VMs, and deregister runners.

The handoff is strictly opt-in and off by default:

- **Unset** (the normal operator run): behaviour is unchanged. Nothing extra is
  written and console output is identical to before.
- **Set** `TIMING_TREE_OUTPUT_PATH` to a file path: each script serialises its
  phase tree to that path in its outer `finally` - on success **and** failure -
  so the caller can graft this run's timings under the runner part that shelled
  out to it. This is how **Infrastructure-E2E** turns an opaque "register
  runners" part into its per-stage breakdown.

The variable name is a neutral cross-process contract owned by the
`Export-PhaseTimingTreeIfRequested` shim, not by this repo; the scripts never
name a test framework.

---

## Ansible runner flow (Common-Ansible substrate)

Alongside the PowerShell orchestrators above, this repo owns an **Ansible**
implementation of the same runner lifecycle. It is the runner-domain consumer
of the **Common-Ansible** substrate: the reusable dispatch bridge, controller
venv, inventory/router resolution, and host file server live in Common-Ansible,
while the runner roles, playbooks, and operator wrappers live here under the
`hyper-v/ubuntu/Ansible/` slice.

### Layout

All Ansible files live under `hyper-v/ubuntu/Ansible/`; the paths in the table
below are relative to that slice.

| Kind | Here | Purpose |
|---|---|---|
| Roles | `roles/runner_entry_resolve`, `roles/runner_binary`, `roles/runner_registration`, `roles/runner_service` | Resolve a host's runner entries; cache/extract the tarball; reconcile GitHub registration; install the systemd unit and deliver `/etc/environment` to it |
| Playbooks | `playbooks/register-runners.yml`, `playbooks/deregister-runners.yml`, `playbooks/runner-status.yml` (+ `playbooks/tasks/`, `playbooks/files/`) | Compose the roles per direction; the status play's per-host steps and the on-VM egress diagnosis script |
| Wrappers | `ops/register-runners.sh`, `ops/deregister-runners.sh` (+ `.bat`), `ops/runner-status.sh` | Operator entry points |
| Domain helpers | `ops/_build-extra-vars-GitHubRunners.sh`, `ops/_require-gh-token.sh`, `ops/_stage-runner-tarball.sh`, `ops/_decode-json-escapes.sh`, `ops/_resolve-runner-version.ps1`, `ops/_ensure-runner-tarball.ps1` | Runner-domain extra-vars, token acquisition, tarball staging, status report decoding |

The runner config secret is **not** Ansible-specific: both this Ansible flow
and the PowerShell orchestrators read the same `GitHubRunnersConfig-<Suffix>`
secret from the local SecretStore vault. It is written once by the shared
`hyper-v/ubuntu/shared/setup-secrets.ps1` (see [Quick start](#quick-start)), so
there is no separate Ansible secrets entry point.

### Consuming Common-Ansible

Common-Ansible is consumed as a **sibling checkout** (cloned next to this repo
under the same parent directory; override with `COMMON_ANSIBLE_ROOT`). The
roles are not standalone - they read the bridge's extra-vars/inventory
contract - so roles and bridge are one substrate, taken together through one
checkout. `ops/imports/_common-ansible-root.sh` resolves that root once;
`ops/bootstrap-controller.sh` is a thin shim over the substrate's shared
consumer bootstrap (`ops/bootstrap-controller-consumer.sh`), reusing the
controller venv rather than building its own.

Each wrapper declares this repo as the consumer through the bridge's `CA_*`
contract: `CA_CONSUMER_ROOT` points the bridge at this repo so it runs *this*
repo's playbook, prepends this repo's `roles/` to `ANSIBLE_ROLES_PATH` (the
substrate `roles/` stays on the path for any reusable role), and resolves the
`_build-extra-vars-GitHubRunners.sh` fragment from `ops/` here (the composer
derives that name from the declared `GitHubRunners` vault). The wrappers also
declare the `VmProvisioner` inventory vault, the `GitHubRunners` vault on top
of it, and the GitHub token requirement.

```bash
# Store the runner config in the local vault once (shared with the
# PowerShell flow; run from PowerShell).
#   pwsh ./hyper-v/ubuntu/shared/setup-secrets.ps1 -ConfigFile C:\private\runners-config.json -SecretSuffix Production

cd hyper-v/ubuntu/Ansible

# Bootstrap the controller once (reuses the Common-Ansible venv).
ops/bootstrap-controller.sh        # or double-click ops\bootstrap-controller.bat

# The bridge reads the vault secrets stored under this lifecycle label.
export SECRET_SUFFIX=Production

# Register / status / deregister (each prompts for a GitHub token).
ops/register-runners.sh
ops/runner-status.sh
ops/deregister-runners.sh           # add --force to clear unreachable VMs via the API
```

### Reading the runner status report

`ops/runner-status.sh` changes nothing.
It prints one line per declared runner, green for UP and red for DOWN, then a count:

```text
ubuntu-02-ci/ci-runner: DOWN [service=active, github=offline, egress=unreachable (router-uplink-down: router 10.10.0.1 has no way out; ...)]
0 UP, 1 DOWN of 1 declared runner(s).
```

A runner is UP when its systemd unit is active and GitHub shows it online.
A DOWN runner is a normal result, so the run still exits 0.

| Field | Values | Meaning |
|---|---|---|
| `service` | `active`, `inactive` | The runner's systemd unit on the VM. |
| `github` | `online`, `offline`, `absent`, or a failed query's reason | GitHub's view of the runner, asked from the controller. `absent`: GitHub does not list it. A query GitHub refused shows its reason and fix instead, as [listed below](#failed-github-queries). A `(busy)` suffix follows while the runner works a job. |
| `egress` | `ok`, `unreachable` | Whether the VM itself can reach GitHub. Context only: it never changes UP or DOWN. |

`egress` is what tells two DOWN runners apart when both read `service=active, github=offline`.
With `egress=ok` the listener is stale, and restarting the runner's service reconnects it.
With `egress=unreachable` the VM has no path out, and the parentheses say where it breaks.

Two options narrow or widen a run:

- `--limit <vm-name>` checks one VM.
- `-v` also prints the probe log behind an egress verdict.

#### Failed GitHub queries

When GitHub refuses the query for a repository, every runner of that repository shows the reason,
with its fix in parentheses:

```text
github=token-rejected (the token is expired, revoked or mistyped; paste a valid one)
```

A rejected token is rejected for every repository,
so after the first 401 the check stops querying GitHub for that VM's other repositories,
and their runners show the same reason.

Registering and removing runners explain a refused GitHub call the same way, and then stop.
Both implementations read the reasons and fixes from one file,
[github-api-failure-reasons.json](hyper-v/ubuntu/shared/github-api-failure-reasons.json),
so their wording matches.

| Reason | What happened | Fix |
|---|---|---|
| `token-rejected` | GitHub answered 401. | Paste a valid token: this one is expired, revoked or mistyped. |
| `access-denied` | GitHub answered 403, and its own message is quoted. | Most often the token lacks the `repo` scope (classic) or the Administration permission (fine-grained), or its owner lacks admin access to the repository. See [Token requirements](#token-requirements). |
| `rate-limited` | GitHub answered 403 or 429 with the token's request budget at zero, or asked the caller to wait (a `Retry-After` header). | Wait for the budget to reset. |
| `repository-not-found` | GitHub answered 404, which is also how it hides a repository the token cannot see. | Check the token's access, and the `githubUrl` in the runner config. |
| `github-unreachable` | No answer came from the GitHub API. | Check the internet access of the machine that called it. |
| `github-error` | GitHub answered with a 5xx status, shown in the fix. | Try again later. |
| `query-failed-http-N` | Any other status, with GitHub's message quoted when it sent one. | Look the status up in GitHub's REST API docs. |

Run with `-v` to see the HTTP status of each page the check read.

#### Egress verdicts

When the egress check fails, the play runs `playbooks/files/diagnose-vm-egress.sh` on the VM.
It walks the path out, from the VM through the router VM to the Windows host,
and names the first hop that fails, with its fix.
The router VM is not in the play's inventory, so its side is inferred from the workload VM.

| Verdict | What is wrong | Fix |
|---|---|---|
| `vm-unreachable` | SSH to the VM failed, so nothing was probed. | Start the VM, or check the router VM it is reached through. |
| `probe-tool-missing` | A probe tool is not installed on the VM: `ip`, `ping`, `timeout`, `getent`, `nslookup` or `curl`. | Install the tool the verdict names. |
| `no-default-gateway` | The VM has no default route through a gateway. | Check its netplan gateway. |
| `gateway-unreachable` | The router answers neither ping nor a connection to its DNS port. | Start the router VM, or check the VM's switch. |
| `vm-resolver-misconfigured` | The router answers DNS, and the VM's own resolver does not. | Check systemd-resolved and the VM's netplan nameservers. |
| `router-dns-refused` | The router refuses DNS. | Restart dnsmasq on the router VM. |
| `router-upstream-dns-silent` | The router forwards traffic, and its upstream DNS, the host's ICS proxy, is silent. | The host fix below. |
| `router-uplink-down` | The router has no way out at all. | The host fix below. |
| `router-dns-error` | The router answered DNS with an error, quoted in the verdict. | Follow the quoted error. |
| `https-cert-rejected` | GitHub answers, and its certificate is rejected. | Check the VM's clock, and any TLS interception past the router. |
| `https-failed` | The name resolves and a raw IP answers, yet HTTPS to GitHub fails. | Check filtering past the router. |
| `transient` | Every hop answers now; the failure did not repeat. | Run the report again. Nothing to fix if it stays clear. |

**The host fix.** Two verdicts point at the Windows host.
Look for a VPN first: one that holds the host's default route takes the traffic ICS forwards,
so the VMs lose their way out while the host itself stays online.
With no VPN in the way, run `.\scripts\Test-HostNetworkPreflight.ps1 -AutoRepair` from Infrastructure-Vm-Provisioner.
That preflight reports the VPN case too, and cannot repair it.

**The probe log.** Under `-v` each probe shows its exit code and the last line it printed:

```text
gateway: 10.10.0.1
ping 10.10.0.1: exit 0: rtt min/avg/max/mdev = 0.284/0.284/0.284/0.000 ms
getent api.github.com: exit 124
nslookup api.github.com via 10.10.0.1: exit 1: ;; no servers could be reached
curl https://1.1.1.1: exit 28: curl: (28) Connection timed out after 5002 milliseconds
```

Here the router answers ping, the VM's own lookup outlasts its timeout (exit 124),
the router's DNS reaches no server, and a raw public IP is out of reach: `router-uplink-down`.

### Reaching the substrate host file server

Target VMs fetch the actions/runner tarball from a Windows-side file server
the bridge spins up over the Hyper-V internal switch, rather than over the
NAT-bound github.com path. The file server itself is substrate (it serves any
directory); the *runner-tarball* knowledge is this repo's. So
`ops/register-runners.sh` pre-stages: `_stage-runner-tarball.sh` resolves the
runner version and caches the tarball Windows-side, then the wrapper hands the
bridge the staged directory and version through the contract
(`CA_NEEDS_HOST_FILE_SERVER=1`, `CA_HOST_FILE_SERVER_DIR`,
`CA_HOST_FILE_SERVER_VERSION`). The bridge serves that directory and threads
the base URL + version into the `runner_binary` role's download. The deregister
and status flows fetch nothing, so they leave the file server off.

---

## CI and linting

The PowerShell logic is tested with Pester via `scripts\Run-Tests.ps1`. The
YAML and Bash surfaces (workflows, the `*.sh` runners) are linted by a
separate suite that delegates to **Common-Automation** so every repo lints
against one shared engine - no per-repo copies of the lint config to drift.

| Workflow | Runs | Calls |
|---|---|---|
| `.github/workflows/ci-yaml.yml` | actionlint, action-validator, yamllint | Common-Automation reusable `ci-yaml.yml` |
| `.github/workflows/ci-ansible.yml` | ansible-lint | Common-Ansible reusable `ci-ansible.yml` |
| `.github/workflows/ci-bash.yml` | shellcheck, check-sh-executable, bats | Common-Automation reusable `ci-bash.yml` |

Ansible linting is re-homed: it now comes from **Common-Ansible**'s
`ci-ansible.yml` (a hash-locked controller venv, not a Docker image), not from
the cross-cutting `ci-yaml.yml`. Each linter auto-skips when its surface is
absent, so a repo with no Ansible or no Bash still gets a green run.

To reproduce the exact CI locally (Git Bash + Docker), use the main runner. It
runs the full lint suite AND the bats tests - the local equivalent of this
repo's `ci-yaml.yml` + `ci-bash.yml`:

```bash
# MAIN entry: full lint suite + bats tests (local ci-yaml.yml + ci-bash.yml).
scripts/run-ci-yaml-and-bash.sh              # or double-click scripts\run-ci-yaml-and-bash.bat
```

To run just one half:

```bash
# Lint half only (shellcheck, actionlint, action-validator, yamllint,
# ansible-lint). Distinct from the Pester runner Run-Tests.ps1; runs no
# PowerShell tests.
scripts/run-lint-yaml-and-bash.sh            # or double-click scripts\run-lint-yaml-and-bash.bat

# Bats test half only.
scripts/run-tests-bash.sh                    # or double-click scripts\run-tests-bash.bat

# Re-stage the +x bit on tracked *.sh files (Windows checkouts drop it,
# which trips the check-sh-executable gate).
scripts/fix-permissions.sh     # or scripts\fix-permissions.bat
```

All three runners are thin shims over Common-Automation's engine, pointed at
this repo via the `CONSUMER_REPO_PATH` env var, so a sibling
checkout at `..\Common-Automation` is required. `.gitattributes` pins `*.sh`
to LF and `*.bat` to CRLF - Linux CI runners reject CRLF shebangs.

---

## Repo structure

This repo carries **two runner implementations** plus the secret store they
share, organised as self-contained slices under `hyper-v/ubuntu/`. Each slice
holds its own code **and** tests:

| Bucket | Slice |
|---|---|
| **Shared** | `hyper-v/ubuntu/shared/` — `setup-secrets.ps1` (writes the vault both impls read) + module deps |
| **PowerShell impl** | `hyper-v/ubuntu/PowerShell/` — orchestrators + per-step logic |
| **Ansible impl** (Common-Ansible consumer) | `hyper-v/ubuntu/Ansible/` — roles, playbooks, ops wrappers, requirements |
| **Tooling** | `.github/`, `scripts/`, `ansible.cfg` (lint shim, see below), `.gitattributes`, `docs/` |

```text
hyper-v/ubuntu/
  shared/                       Used by both impls
    setup-secrets.ps1             Store runner config in the local vault
    runner-dashboard.ps1          Live board - what each runner is running now
    dashboard/                    Frame formatting, elapsed rendering, key polling
    Install-ModuleDependencies.ps1
    Tests/                        setup-secrets.Tests.ps1 + dashboard/
  PowerShell/                   PowerShell runner implementation
    register-runners.ps1          Thin entry point; delegates to Invoke-RunnerReconcileRun (up direction)
    deregister-runners.ps1        Thin entry point; delegates to Invoke-RunnerReconcileRun (down direction)
    registration/
      common/ {config,github,infra,service}   Shared read/parse/connectivity/service helpers
      common/Invoke-RunnerReconcileRun.ps1    Shared orchestrator: vault reads + router resolution + phase-timing envelope
      up/     {binary,github,registration,service} + Invoke-VmRunnerGroup.ps1
      down/   {binary,github,registration,service} + Invoke-VmDeregisterGroup.ps1
    Tests/
      registration/ {common,up,down}            Unit tests mirroring the impl
      Integration.DockerTarget/                 Live SSH target via Docker
      register-runners.Tests.ps1  deregister-runners.Tests.ps1
  Ansible/                      Ansible runner implementation (Common-Ansible consumer)
    ops/                          Operator wrappers + domain helpers
      register-runners.sh / .bat      Register entry (pre-stages tarball, declares the CA_* contract)
      deregister-runners.sh / .bat    Deregister entry (--force clears unreachable VMs via the API)
      runner-status.sh                Read-only UP/DOWN status report
      bootstrap-controller.sh / .bat  Reuse the Common-Ansible controller venv
      _build-extra-vars-GitHubRunners.sh  Runner-domain extra-vars fragment
      _stage-runner-tarball.sh        Resolve runner version + cache the tarball Windows-side
      _require-gh-token.sh            GitHub PAT acquisition (per-invocation, never vaulted)
      _decode-json-escapes.sh         Decode the JSON escapes in the status report's output
      _resolve-runner-version.ps1  _ensure-runner-tarball.ps1   Runner version/tarball helpers
      imports/                        Cross-repo resolvers (Common-Ansible + Common-Automation)
    playbooks/                    register/deregister/runner-status.yml
      tasks/                          Status play's per-host steps: SSH check, egress, units, GitHub
      files/diagnose-vm-egress.sh     On-VM walk naming the first broken hop out and its remedy
    roles/                        runner_entry_resolve, runner_binary, runner_registration, runner_service
    requirements.yml              Galaxy collections (molecule + bootstrap)
    Tests/
      molecule/                     Molecule scenarios per runner role + runner_status (Docker driver)
      ops/                          Bats for the operator wrappers + helpers
      playbooks/files/              Bats for the egress diagnosis script + its probe-tool stubs
      ansible/                      Controller-only playbook smoke test + fixture inventory
      _bats-helpers.sh              Shared bats fixtures (bash path, scratch dir, logger stubs)
      mock-github-api.py            Shared mock GitHub API for the runner-side tests
ansible.cfg                     Lint shim: keeps the fleet ansible-lint gate active for the
                                nested Ansible slice (roles_path -> hyper-v/ubuntu/Ansible/roles).
                                NOT used at runtime - the bridge uses the substrate's ansible.cfg.
.github/workflows/
  ci-yaml.yml                   Delegates to Common-Automation reusable ci-yaml.yml
  ci-ansible.yml                Delegates to Common-Ansible reusable ci-ansible.yml
  ci-bash.yml                   Delegates to Common-Automation reusable ci-bash.yml
scripts/
  run-ci-yaml-and-bash.sh / .bat            MAIN local runner: full lint suite + bats tests
  run-lint-yaml-and-bash.sh / .bat          Lint half only (cross-cutting linters + ansible-lint)
  run-lint-ansible.sh                       ansible-lint via the shared Common-Ansible controller venv
  run-tests-bash.sh / .bat                  Bats test half only
  Run-Tests.ps1  Run-IntegrationTests.ps1   Pester unit / integration runners
  fix-permissions.sh / .bat                 Re-stage +x on tracked *.sh via the shared engine
.gitattributes                  Pins *.sh to LF and *.bat to CRLF
```
