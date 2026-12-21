
### 🧰 `CLI-&-Script-Reference.md`

> _For power users automating or debugging._

```markdown
# 🧰 CLI & Script Reference — Command Overview

| Script | Function | Type |
|--------|-----------|------|
| `provision-security.sh` | Full system hardening (idempotent) | Core |
| `verify-security-json.sh` | Audit only → JSON output | Verification |
| `install-security.sh` | Install required packages | Setup |
| `linux-setup-ui.sh` | Text-based menu (TUI) | Interface |
| `install-falco.sh` | Falco runtime setup | Optional |

## Modes
```bash
sudo bash scripts/provision-security.sh audit --profile desktop --quick
sudo bash scripts/provision-security.sh harden --profile server
```

> ⚠️ `audit` currently runs the full hardening provisioning (packages, UFW, timers) as well as the read-only Lynis audit. Use `harden` for explicit hardening. A truly read-only audit mode is tracked in issue #5.

JSON Output
-----------

Located in `/var/log/linux-setup/provision-security_*.json`

➡️ For GUI usage, see [🖥️ GUI Dashboard (Qt)](docs/wiki/GUI-Dashboard-(Qt))

---

## Consent on the CLI (issue #86)

- `linux-setup plan [--profile P] [--json]` — read-only preview, no root.
- `linux-setup harden` / `fix <id>` — on interactive terminals the plan
  is shown and confirmation requested before applying; `--yes` skips
  the prompt for automation. Non-interactive runs proceed without
  prompting. After the run an outcome report is printed before the JSON.

---

## Capability matrix (issue #78)

Every capability is reachable from CLI, GUI and TUI:

| Capability | CLI (`linux-setup …`) | GUI | TUI |
|------------|----------------------|-----|-----|
| Audit | `audit [--quick]` | Run Quick Audit | verify |
| Preview / plan | `plan [--json]` | shown before Apply | — (read-only, CLI) |
| Harden | `harden [--yes]` | Apply All Safe Fixes (consent) | apply / install |
| Targeted fix | `fix <id> [--yes]` | Apply Fix per finding (consent) | apply |
| Process check | `processes [--json]` | Check Processes | processes |
| Compliance scan | `compliance [--json]` | findings via reports | compliance |
| Rollback | `rollback list / restore` | backups via CLI (browser: follow-up) | rollback (list) |
| Settings | `config list/get/set` | Settings dialog | — |
| Latest report | `latest` | loads on start | summary |

Root changes always require preview + explicit consent + polkit (#86).
