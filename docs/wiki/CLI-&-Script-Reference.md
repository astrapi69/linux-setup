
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
