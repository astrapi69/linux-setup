# gui/main_window.py
import asyncio
import html
import json
import os
import pwd
import subprocess
from PySide6 import QtWidgets, QtCore
from . import consent
from .backend_client import BackendClient


class MainWindow(QtWidgets.QWidget):
    def __init__(self, client: BackendClient):
        super().__init__()
        self.client = client
        self.setWindowTitle("Linux Setup – Security Dashboard")
        self.resize(800, 600)

        # Main layout
        self.main_layout = QtWidgets.QVBoxLayout(self)

        # Status bar
        self.status_label = QtWidgets.QLabel("Loading latest report...")
        self.main_layout.addWidget(self.status_label)

        # Scroll area for findings
        self.scroll = QtWidgets.QScrollArea()
        self.scroll.setWidgetResizable(True)
        self.scroll_content = QtWidgets.QWidget()
        self.findings_layout = QtWidgets.QVBoxLayout(self.scroll_content)
        self.scroll.setWidget(self.scroll_content)
        self.main_layout.addWidget(self.scroll)

        # Buttons
        btn_row = QtWidgets.QHBoxLayout()
        self.btn_audit = QtWidgets.QPushButton("Run Quick Audit")
        self.btn_processes = QtWidgets.QPushButton("Check Processes")
        self.btn_aide = QtWidgets.QPushButton("AIDE Check")
        self.btn_compliance = QtWidgets.QPushButton("Compliance Scan")
        self.btn_backups = QtWidgets.QPushButton("Backups")
        self.btn_harden = QtWidgets.QPushButton("Apply All Safe Fixes")
        self.btn_open_report = QtWidgets.QPushButton("Open Full Report")
        self.btn_settings = QtWidgets.QPushButton("Settings")
        btn_row.addWidget(self.btn_audit)
        btn_row.addWidget(self.btn_processes)
        btn_row.addWidget(self.btn_aide)
        btn_row.addWidget(self.btn_compliance)
        btn_row.addWidget(self.btn_backups)
        btn_row.addWidget(self.btn_harden)
        btn_row.addWidget(self.btn_open_report)
        btn_row.addWidget(self.btn_settings)
        self.main_layout.addLayout(btn_row)

        # Connect buttons
        self.btn_audit.clicked.connect(lambda: asyncio.create_task(self.run_audit()))
        self.btn_processes.clicked.connect(lambda: asyncio.create_task(self.run_process_check()))
        self.btn_aide.clicked.connect(lambda: asyncio.create_task(self.run_aide_check()))
        self.btn_compliance.clicked.connect(lambda: asyncio.create_task(self.run_compliance_scan()))
        self.btn_backups.clicked.connect(lambda: asyncio.create_task(self.open_backups()))
        self.btn_harden.clicked.connect(lambda: asyncio.create_task(self.apply_all_safe()))
        self.btn_open_report.clicked.connect(self.open_report)
        self.btn_settings.clicked.connect(self.open_settings)

        # Load data
        asyncio.create_task(self.load_latest())

    def clear_findings(self):
        while self.findings_layout.count():
            child = self.findings_layout.takeAt(0)
            if child.widget():
                child.widget().deleteLater()

    def _begin_action(self, text):
        """Central progress feedback while an action runs (issue #120)."""
        self.status_label.setText(f"⏳ {text}...")
        self.clear_findings()
        label = QtWidgets.QLabel(f"⏳ {text} — please wait…")
        label.setStyleSheet("color: gray; font-size: 14px;")
        self.findings_layout.addWidget(label)

    def display_error(self, text):
        """Central error card instead of a silent status line (issue #120)."""
        self.status_label.setText("❌ Action failed")
        self.clear_findings()
        label = QtWidgets.QLabel(str(text))
        # Plain text: no HTML escaping artifacts like &#x27; (issue #120).
        label.setTextFormat(QtCore.Qt.TextFormat.PlainText)
        label.setWordWrap(True)
        label.setStyleSheet("color: red; font-size: 14px;")
        self.findings_layout.addWidget(label)

    async def load_latest(self):
        try:
            data = await self.client.get_latest()
            state = data.get("state") or {}
            findings = state.get("findings", [])
            self.display_findings(findings)
            self.status_label.setText(f"✅ Last run: {state.get('ts', 'unknown')} | {len(findings)} findings")
        except Exception as e:
            self.display_error(f"Failed to load report: {e}")

    def display_findings(self, findings):
        self.clear_findings()
        if not findings:
            self.findings_layout.addWidget(QtWidgets.QLabel("No security findings. System looks good! 🛡️"))
            return

        for f in findings:
            card = self.create_finding_card(f)
            self.findings_layout.addWidget(card)

        self.findings_layout.addStretch()

    def create_finding_card(self, finding):
        frame = QtWidgets.QFrame()
        frame.setFrameShape(QtWidgets.QFrame.Shape.StyledPanel)
        layout = QtWidgets.QVBoxLayout(frame)

        # Title + severity
        title = QtWidgets.QLabel(f"<b>{html.escape(finding['title'])}</b>")
        severity = finding.get("severity", "info").lower()
        color = {"high": "red", "medium": "orange", "low": "green"}.get(severity, "gray")
        title.setStyleSheet(f"color: {color}; font-size: 14px;")

        # Description
        desc = QtWidgets.QLabel(finding.get("description", ""))
        desc.setWordWrap(True)

        # Fix button
        btn_fix = QtWidgets.QPushButton("Apply Fix")
        btn_fix.clicked.connect(lambda _, fid=finding["id"]: self._confirm_fix(fid))

        layout.addWidget(title)
        layout.addWidget(desc)
        layout.addWidget(btn_fix)

        # Links (optional)
        links = finding.get("links", [])
        if links:
            link_label = QtWidgets.QLabel(f"<a href='{html.escape(links[0], quote=True)}'>Learn more</a>")
            link_label.setOpenExternalLinks(True)
            layout.addWidget(link_label)

        return frame

    def _confirm_fix(self, fix_id: str):
        # Sync context: modal dialogs must not run inside async tasks
        # (qasync reentrancy crash, issue #122).
        confirm = QtWidgets.QMessageBox.question(
            self,
            "Confirm fix",
            consent.format_fix_plan(fix_id),
        )
        if confirm != QtWidgets.QMessageBox.StandardButton.Yes:
            self.status_label.setText("Cancelled — nothing was changed.")
            return
        asyncio.create_task(self._apply_fix(fix_id))

    async def _apply_fix(self, fix_id: str):
        try:
            result = await self.client.fix(fix_id)
        except Exception as e:
            self.display_error(f"Fix failed: {e}")
            return
        self.status_label.setText(f"✅ Applied fix: {fix_id}")
        QtCore.QTimer.singleShot(0, lambda: self._show_applied_report(result))
        asyncio.create_task(self.load_latest())  # refresh

    def _default_profile(self):
        # Use the configured default profile (issue #78, settings #88).
        try:
            import sys
            from pathlib import Path

            sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
            import settings

            return settings.user_store().get("profile.default")
        except Exception:
            return "desktop"

    async def run_process_check(self):
        self._begin_action("Checking running processes")
        try:
            report = await self.client.process_check()
        except Exception as e:
            self.display_error(f"Process check failed: {e}")
            return
        if report.get("error"):
            self.display_error(
                f"Process check: {report['error']}\n{report.get('stderr', '')}"
            )
            return
        findings = report.get("findings", [])
        self.display_findings(findings)
        self.status_label.setText(
            f"✅ Process check: {report.get('checked', '?')} processes | {len(findings)} findings"
        )

    async def run_aide_check(self):
        self._begin_action("Running AIDE integrity check (can take a while)")
        try:
            report = await self.client.aide_check()
        except Exception as e:
            self.display_error(f"AIDE check failed: {e}")
            return
        if report.get("error"):
            self.display_error(f"AIDE check: {report['error']}\n{report.get('stderr', '')}")
            return
        findings = report.get("findings", [])
        self.display_findings(findings)
        self.status_label.setText(f"✅ AIDE check: {len(findings)} findings")

    async def run_compliance_scan(self):
        self._begin_action("Running compliance scan (can take a while)")
        try:
            report = await self.client.compliance_scan()
        except Exception as e:
            self.display_error(f"Compliance scan failed: {e}")
            return
        if report.get("error"):
            self.display_error(
                f"Compliance scan: {report['error']}\n{report.get('stderr', '')}"
            )
            return
        findings = report.get("findings", [])
        self.display_findings(findings)
        self.status_label.setText(f"✅ Compliance scan: {len(findings)} failed rules")

    async def open_backups(self):
        try:
            data = await self.client.list_backups()
        except Exception as e:
            self.display_error(f"Could not list backups: {e}")
            return
        if data.get("error"):
            self.display_error(f"Could not list backups: {data['error']}")
            return
        # Hand over to sync context for the modal dialogs (issue #122).
        QtCore.QTimer.singleShot(0, lambda: self._choose_backup(data.get("backups", [])))

    def _choose_backup(self, backups):
        if not backups:
            QtWidgets.QMessageBox.information(self, "Backups", "No config backups yet.")
            return
        item, ok = QtWidgets.QInputDialog.getItem(
            self, "Backups", "Select a backup to restore:", backups, 0, False
        )
        if not ok or not item:
            return
        # Derive the target from the backup name (<name>_<timestamp>).
        base = item.rsplit("_", 2)[0]
        targets = {
            "sshd_config": "/etc/ssh/sshd_config",
            "00-linux-setup.conf": "/etc/ssh/sshd_config.d/00-linux-setup.conf",
            "99-linux-setup.conf": "/etc/sysctl.d/99-linux-setup.conf",
            "linux-setup.local": "/etc/fail2ban/jail.d/linux-setup.local",
            "linux-setup.rules": "/etc/audit/rules.d/linux-setup.rules",
        }
        target = targets.get(base)
        if not target:
            QtWidgets.QMessageBox.warning(
                self, "Backups", f"No known restore target for {item}; use the CLI."
            )
            return
        confirm = QtWidgets.QMessageBox.question(
            self,
            "Confirm restore",
            f"Restore {item} -> {target} with root privileges?\n"
            "sshd_config restores are validated before reload.",
        )
        if confirm != QtWidgets.QMessageBox.StandardButton.Yes:
            self.status_label.setText("Cancelled — nothing was changed.")
            return
        asyncio.create_task(self._restore_backup(item, target))

    async def _restore_backup(self, item, target):
        try:
            result = await self.client.restore_backup(f"/var/backups/linux-setup/{item}", target)
        except Exception as e:
            self.display_error(f"Restore failed: {e}")
            return
        if result.get("ok"):
            self.status_label.setText(f"✅ Restored {item} -> {target}")
        else:
            self.display_error(f"Restore failed: {result.get('output', '')[:200]}")

    async def apply_all_safe(self):
        # Preview -> explicit consent -> apply -> outcome report (issue #86).
        profile = self._default_profile()
        self._begin_action("Preparing preview")
        try:
            plan = await self.client.preview(profile=profile)
        except Exception as e:
            self.display_error(f"Preview failed: {e}")
            return
        if plan.get("error"):
            self.display_error(f"Preview failed: {plan['error']}\n{plan.get('stderr', '')}")
            return
        # Hand over to sync context for the modal consent dialog (issue #122).
        QtCore.QTimer.singleShot(0, lambda: self._confirm_harden(plan, profile))

    def _confirm_harden(self, plan, profile):
        box = QtWidgets.QMessageBox(self)
        box.setWindowTitle("Confirm system changes")
        box.setText("Review the planned changes. Nothing has been applied yet.")
        box.setDetailedText(consent.format_plan(plan))
        box.setStandardButtons(
            QtWidgets.QMessageBox.StandardButton.Ok
            | QtWidgets.QMessageBox.StandardButton.Cancel
        )
        box.button(QtWidgets.QMessageBox.StandardButton.Ok).setText("Apply changes")
        if box.exec() != QtWidgets.QMessageBox.StandardButton.Ok:
            self.status_label.setText("Cancelled — nothing was changed.")
            return
        asyncio.create_task(self._apply_harden(profile))

    async def _apply_harden(self, profile):
        self._begin_action("Applying (authentication may be required)")
        try:
            meta = await self.client.harden(profile=profile)
        except Exception as e:
            self.display_error(f"Harden failed: {e}")
            return
        findings = meta.get("findings", [])
        self.display_findings(findings)
        self.status_label.setText(f"✅ Harden finished: {len(findings)} findings")
        QtCore.QTimer.singleShot(0, lambda: self._show_applied_report(meta))

    def _show_applied_report(self, meta):
        report = QtWidgets.QMessageBox(self)
        report.setWindowTitle("Applied changes — result")
        report.setText("The run finished. Review the outcome below.")
        report.setDetailedText(consent.format_applied(meta))
        report.exec()

    async def run_audit(self):
        self._begin_action("Running quick audit")
        try:
            meta = await self.client.audit(profile=self._default_profile(), quick=True)
        except Exception as e:
            self.display_error(f"Audit failed: {e}")
            return
        findings = meta.get("findings", [])
        self.display_findings(findings)
        self.status_label.setText(f"✅ Audit finished: {len(findings)} findings")

    def open_settings(self):
        from .settings_dialog import SettingsDialog

        SettingsDialog(self.client, self).exec()

    def open_report(self):
        # Mirror the report path provision-security.sh computes for $USER_HOME.
        sudo_user = os.environ.get("SUDO_USER")
        if sudo_user and os.path.expanduser("~") == "/root":
            try:
                import pwd
                report_path = pwd.getpwnam(sudo_user).pw_dir + "/linux-setup-report/latest.md"
            except KeyError:
                report_path = "/root/linux-setup-report/latest.md"
        else:
            report_path = os.path.expanduser("~/linux-setup-report/latest.md")
        if os.path.exists(report_path):
            subprocess.run(["xdg-open", report_path])
        else:
            self.status_label.setText("Report not found.")