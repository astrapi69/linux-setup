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
