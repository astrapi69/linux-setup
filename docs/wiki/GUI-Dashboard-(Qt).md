### 🖥️ GUI-Dashboard

> *Complements your new `gui/app.py` & `main_window.py`.*

```markdown
# 🖥️ GUI Dashboard (Qt) — Visual Security Control

## 📦 Setup
```bash
python3 -m venv ~/.venvs/linux-setup-gui
source ~/.venvs/linux-setup-gui/bin/activate
pip install PySide6 dbus-next qasync
```

▶️ Launch
---------

```bash
python gui/app.py
```

### Features

* 🔍 List audit findings
    
* 🛠️ Apply fixes (async)
    
* 📄 Open `latest.md` report
    
* 🕓 Auto-refresh on audit complete
    

The GUI communicates with the backend via **D-Bus** (`org.astrapi.LinuxSetup1`).

## 🧰 Installation via Poetry

The GUI is now packaged as a Poetry app.  
You can install and launch it directly:

```bash
# Install with GUI extras
poetry install --with gui

# Launch the dashboard
poetry run linux-setup-gui
````

> The `linux-setup-gui` script is automatically added from `pyproject.toml`
> (`[tool.poetry.scripts]` entry).

````

Note: **PySide6** requires Python `<3.14`, so you should have Python 3.9 – 3.12.


➡️ See also [⚙️ Configuration & Profiles](Configuration-&-Profiles)

---

## 🔐 Consent flow (issue #86)

The GUI runs **without root privileges**. Before any root-level change:

1. **Preview** — the daemon's read-only `Preview` method returns a plan
   (packages, config writes with create/update/unchanged, services,
   firewall rules per profile).
2. **Report + consent** — the GUI shows the plan ("what will be done")
   and requires an explicit click on *Apply changes*. Nothing is
   applied before that.
3. **Authentication** — polkit (`auth_admin_keep`) authorizes the caller.
4. **Plan binding** — the daemon remembers the previewed plan hash per
   caller; `Harden` refuses to apply if the plan changed since consent.
5. **Outcome report** — after the run the GUI shows what was applied,
   the status and the findings.

CLI equivalent: `linux-setup plan [--json]`, and `harden`/`fix` ask for
confirmation on interactive terminals (`--yes` skips for automation).
