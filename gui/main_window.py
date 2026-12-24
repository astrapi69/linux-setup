# gui/main_window.py
import asyncio
import datetime
import html
import json
import os
import pwd
import subprocess
from PySide6 import QtWidgets, QtCore, QtGui
from . import audit_actions, consent, consent_logic, findings_logic, run_progress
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

        # Shell-like output log (issue #128): monospace, read-only.
        self.output_view = QtWidgets.QPlainTextEdit()
        self.output_view.setReadOnly(True)
        font = QtGui.QFont("Monospace")
        font.setStyleHint(QtGui.QFont.StyleHint.TypeWriter)
        self.output_view.setFont(font)

        # Scroll area for findings
        self.scroll = QtWidgets.QScrollArea()
        self.scroll.setWidgetResizable(True)
        self.scroll_content = QtWidgets.QWidget()
        self.findings_layout = QtWidgets.QVBoxLayout(self.scroll_content)
        self.scroll.setWidget(self.scroll_content)

        # The output log and the finding cards share the room; the user
        # moves the border between them (issue #221).
        self.splitter = QtWidgets.QSplitter(QtCore.Qt.Orientation.Vertical)
        self.splitter.addWidget(self.output_view)
        self.splitter.addWidget(self.scroll)
        self.splitter.setChildrenCollapsible(False)
        self.splitter.setSizes([240, 360])
        self.main_layout.addWidget(self.splitter)
        self._current_findings = []
        self._detail_labels = []

        # Buttons (two rows, issue #128)
        btn_row = QtWidgets.QHBoxLayout()
        # Quick and full audit (issue #78): only the full one runs chkrootkit.
        self.btn_audit = QtWidgets.QPushButton(audit_actions.QUICK.label)
        self.btn_full_audit = QtWidgets.QPushButton(audit_actions.FULL.label)
        self.btn_processes = QtWidgets.QPushButton("Check Processes")
        self.btn_aide = QtWidgets.QPushButton("AIDE Check")
        self.btn_compliance = QtWidgets.QPushButton("Compliance Scan")
        self.btn_backups = QtWidgets.QPushButton("Backups")
        btn_row.addWidget(self.btn_audit)
        btn_row.addWidget(self.btn_full_audit)
        btn_row.addWidget(self.btn_processes)
        btn_row.addWidget(self.btn_aide)
        btn_row.addWidget(self.btn_compliance)
        btn_row.addWidget(self.btn_backups)
        self.main_layout.addLayout(btn_row)

        btn_row2 = QtWidgets.QHBoxLayout()
        self.btn_harden = QtWidgets.QPushButton("Apply All Safe Fixes")
        self.btn_apply_all_fixes = QtWidgets.QPushButton("Apply All Fixes")
        self.btn_show_details = QtWidgets.QPushButton("Show All Details")
        self.btn_open_report = QtWidgets.QPushButton("Open Full Report")
        self.btn_settings = QtWidgets.QPushButton("Settings")
        btn_row2.addWidget(self.btn_harden)
        btn_row2.addWidget(self.btn_apply_all_fixes)
        btn_row2.addWidget(self.btn_show_details)
        btn_row2.addWidget(self.btn_open_report)
        btn_row2.addWidget(self.btn_settings)
        self.main_layout.addLayout(btn_row2)

        # Connect buttons. An action that changes nothing asks first only
        # while the user wants that (consent.preview_readonly, issue #88).
        self.btn_audit.clicked.connect(lambda: self._start_read_only(
            "quick_audit", lambda: self.run_audit(audit_actions.QUICK)))
        self.btn_full_audit.clicked.connect(lambda: self._start_read_only(
            "full_audit", lambda: self.run_audit(audit_actions.FULL)))
        self.btn_processes.clicked.connect(
            lambda: self._start_read_only("process_check", self.run_process_check))
        self.btn_aide.clicked.connect(
            lambda: self._start_read_only("aide_check", self.run_aide_check))
        self.btn_compliance.clicked.connect(
            lambda: self._start_read_only("compliance_scan", self.run_compliance_scan))
        self.btn_backups.clicked.connect(lambda: asyncio.create_task(self.open_backups()))
        self.btn_harden.clicked.connect(lambda: asyncio.create_task(self.apply_all_safe()))
        self.btn_apply_all_fixes.clicked.connect(self._apply_all_fixes)
        self.btn_show_details.clicked.connect(self._show_all_details)
        self.btn_open_report.clicked.connect(self.open_report)
        self.btn_settings.clicked.connect(self.open_settings)

        # Load data
        asyncio.create_task(self.load_latest())

    def clear_findings(self):
        while self.findings_layout.count():
            child = self.findings_layout.takeAt(0)
            if child.widget():
                child.widget().deleteLater()

    def append_output(self, text):
        """Append shell-like output to the central log (issue #128)."""
        if not text:
            return
        ts = datetime.datetime.now().strftime("%H:%M:%S")
        self.output_view.appendPlainText(f"[{ts}] {str(text).rstrip()}")

    def _begin_action(self, text):
        """Central progress feedback while an action runs (issue #120)."""
        self.status_label.setText(f"⏳ {text}...")
        self.append_output(f"$ {text} ...")
        self.clear_findings()
        label = QtWidgets.QLabel(f"⏳ {text} — please wait…")
        label.setStyleSheet("color: gray; font-size: 14px;")
        self.findings_layout.addWidget(label)

    def _set_busy(self, busy):
        """Disable the buttons that start a run while a call is pending (issue #221)."""
        for name, enabled in run_progress.button_states(busy).items():
            getattr(self, name).setEnabled(enabled)

    async def _follow(self, label, call, on_text):
        """Await a daemon call that starts a run, and show the run meanwhile (issue #221).

        gui/run_progress.py follows the call: on_text gets the run's output
        as the daemon reports it, the status line the action (label), the
        time since the start and the step. The buttons that start a run are
        disabled until the call has ended, however it ends; a call that
        fails or is refused is written into the output log with its text.
        """
        self._set_busy(True)
        try:
            return await run_progress.follow(
                self.client, call, on_text,
                lambda progress: self.status_label.setText(
                    run_progress.status_text(label, progress)))
        except Exception as e:
            self.append_output(run_progress.failure_text(e))
            raise
        finally:
            self._set_busy(False)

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
            if data.get("error"):
                self.display_error(f"Failed to load report: {data['error']}")
                return
            state = data.get("state")
            findings = state.get("findings") if isinstance(state, dict) else None
            if not isinstance(findings, list):
                findings = []
            self.display_findings(findings, findings_logic.empty_view_message(state))
            text, good = findings_logic.last_run_status(state)
            self.status_label.setText(("✅ " if good else "") + text)
        except Exception as e:
            self.display_error(f"Failed to load report: {e}")

    def display_findings(self, findings, empty_message="No findings reported by this check."):
        self.clear_findings()
        self._current_findings = findings
        self._detail_labels = []
        if not findings:
            empty = QtWidgets.QLabel(empty_message)
            empty.setWordWrap(True)
            self.findings_layout.addWidget(empty)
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

        layout.addWidget(title)
        layout.addWidget(desc)

        # Details toggle (issue #128)
        detail_label = QtWidgets.QLabel(findings_logic.format_finding_details(finding))
        detail_label.setWordWrap(True)
        detail_label.setStyleSheet("color: #444; font-size: 12px;")
        detail_label.hide()
        self._detail_labels.append(detail_label)
        btn_details = QtWidgets.QPushButton("Details")
        btn_details.clicked.connect(lambda _, lbl=detail_label: lbl.setVisible(not lbl.isVisible()))
        layout.addWidget(btn_details)
        layout.addWidget(detail_label)

        # Fix button only for findings with an implemented fix (issue #128)
        if findings_logic.is_fixable(finding.get("id", "")):
            btn_fix = QtWidgets.QPushButton("Apply Fix")
            btn_fix.clicked.connect(lambda _, fid=finding["id"]: self._confirm_fix(fid))
            layout.addWidget(btn_fix)

        # Links (optional)
        links = finding.get("links", [])
        if links:
            link_label = QtWidgets.QLabel(f"<a href='{html.escape(links[0], quote=True)}'>Learn more</a>")
            link_label.setOpenExternalLinks(True)
            layout.addWidget(link_label)

        return frame

    def _show_all_details(self):
        """Expand/collapse all finding details (issue #128)."""
        if not self._detail_labels:
            return
        show = not any(lbl.isVisible() for lbl in self._detail_labels)
        for lbl in self._detail_labels:
            lbl.setVisible(show)
        self.btn_show_details.setText("Hide All Details" if show else "Show All Details")

    def _apply_all_fixes(self):
        """Consent + sequential apply of all fixable findings (issue #128).

        Sync slot: the modal consent dialog must not run in an async task.
        """
        fixable = [f for f in self._current_findings if findings_logic.is_fixable(f.get("id", ""))]
        if not fixable:
            QtWidgets.QMessageBox.information(
                self, "Apply All Fixes",
                "No fixable findings in the current view.\n"
                "Informational findings (process, sysctl, SSH, AIDE, compliance, ...)\n"
                "have no automatic fix — see the Hardening Guide.",
            )
            return
        confirm = QtWidgets.QMessageBox.question(
            self, "Apply All Fixes", consent.format_apply_all_plan(fixable),
        )
        if confirm != QtWidgets.QMessageBox.StandardButton.Yes:
            self.status_label.setText("Cancelled — nothing was changed.")
            return
        asyncio.create_task(self._apply_fixes_loop([f["id"] for f in fixable]))

    async def _apply_fixes_loop(self, fix_ids):
        self._begin_action(f"Applying {len(fix_ids)} fix(es)")
        last_meta = {}
        outcomes = []
        for number, fid in enumerate(fix_ids, 1):
            # One run per fix; its output follows the output of the one before.
            try:
                meta = await self._follow(
                    f"Applying fix {number} of {len(fix_ids)}: {fid}",
                    self.client.fix(fid), self.append_output)
            except Exception as e:
                outcomes.append((fid, False, f"Fix {fid} was not applied: {e}"))
                self.append_output(outcomes[-1][2])
                continue
            last_meta = meta
            applied, message = findings_logic.fix_outcome(fid, meta)
            outcomes.append((fid, applied, message))
            self.append_output(message)
        summary, any_applied = findings_logic.fix_batch_summary(outcomes)
        if not any_applied:
            self.display_error(summary)
            return
        all_applied = all(o[1] for o in outcomes)
        self.status_label.setText(("✅ " if all_applied else "") + summary)
        if last_meta:
            QtCore.QTimer.singleShot(0, lambda: self._show_applied_report(last_meta))
        asyncio.create_task(self.load_latest())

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
        progress = f"Applying fix {fix_id}"
        self._begin_action(progress)
        try:
            result = await self._follow(progress, self.client.fix(fix_id), self.append_output)
        except Exception as e:
            self.display_error(f"Fix failed: {e}")
            return
        applied, message = findings_logic.fix_outcome(fix_id, result)
        self.append_output(message)
        if not applied:
            self.display_error(message)
            return
        self.status_label.setText(f"✅ {message}")
        QtCore.QTimer.singleShot(0, lambda: self._show_applied_report(result))
        asyncio.create_task(self.load_latest())  # refresh

    def _default_profile(self):
        # Use the configured default profile (issue #78, settings #88).
        try:
            from backend.storage import settings

            return settings.user_store().get("profile.default")
        except Exception:
            return "desktop"

    def _start_read_only(self, action, start):
        """Start an action that changes nothing (issue #88).

        consent_logic decides whether it first shows what will run and
        asks; the user settings are read at each click. Sync slot: the
        modal dialog must not run in an async task (issue #122).
        """
        if consent_logic.asks_first(action, self.client.user_settings()):
            answer = QtWidgets.QMessageBox.question(
                self, consent_logic.READ_ONLY[action].title,
                consent_logic.read_only_preview(action, self._default_profile()),
            )
            if answer != QtWidgets.QMessageBox.StandardButton.Yes:
                self.status_label.setText("Cancelled, nothing was run.")
                return
        asyncio.create_task(start())

    async def run_process_check(self):
        progress = "Checking running processes"
        self._begin_action(progress)
        try:
            report = await self._follow(progress, self.client.process_check(), self.append_output)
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
        progress = "Running AIDE integrity check (can take a while)"
        self._begin_action(progress)
        try:
            report = await self._follow(progress, self.client.aide_check(), self.append_output)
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
        progress = "Running compliance scan (can take a while)"
        self._begin_action(progress)
        try:
            report = await self._follow(progress, self.client.compliance_scan(), self.append_output)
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
            QtWidgets.QMessageBox.information(
                self, "Backups",
                "No config backups yet.\n\n"
                "Before harden changes the content of a file listed on the\n"
                "wiki page Rollback & Recovery, it copies the file to\n"
                "/var/backups/linux-setup/. The SSH fix does the same for\n"
                "/etc/ssh/sshd_config before it edits it.",
            )
            return
        # Show the full location so the user knows where backups live.
        items = [f"/var/backups/linux-setup/{b}" for b in backups]
        item, ok = QtWidgets.QInputDialog.getItem(
            self, "Backups",
            "Backups in /var/backups/linux-setup/ (created automatically\n"
            "before config changes). Select one to inspect and restore:",
            items, 0, False,
        )
        if not ok or not item:
            return
        name = item.rsplit("/", 1)[-1]
        # Derive the target from the backup name (<name>_<timestamp>). Each
        # target is one of BACKED_UP_FILES in scripts/common.sh, the only
        # files rollback.sh restores.
        base = name.rsplit("_", 2)[0]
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
                self, "Backups", f"No known restore target for {name}; use the CLI."
            )
            return
        asyncio.create_task(self._preview_backup(name, target))

    async def _preview_backup(self, name, target):
        try:
            data = await self.client.read_backup(name)
        except Exception as e:
            self.display_error(f"Could not read backup: {e}")
            return
        if data.get("error"):
            self.display_error(f"Could not read backup: {data['error']}")
            return
        QtCore.QTimer.singleShot(0, lambda: self._confirm_restore(name, target, data))

    def _confirm_restore(self, name, target, data):
        box = QtWidgets.QMessageBox(self)
        box.setWindowTitle("Confirm restore")
        box.setText(
            f"Restore {data.get('path', name)}\n-> {target}\n\n"
            "Use 'Show Details' to inspect the backup content before restoring.\n"
            "sshd_config restores are validated before reload."
        )
        box.setDetailedText(data.get("content", "(empty)"))
        box.setStandardButtons(
            QtWidgets.QMessageBox.StandardButton.Ok
            | QtWidgets.QMessageBox.StandardButton.Cancel
        )
        box.button(QtWidgets.QMessageBox.StandardButton.Ok).setText("Restore")
        if box.exec() != QtWidgets.QMessageBox.StandardButton.Ok:
            self.status_label.setText("Cancelled — nothing was changed.")
            return
        asyncio.create_task(self._restore_backup(name, target))

    async def _restore_backup(self, item, target):
        # rollback.sh takes the backup by its name as --list prints it.
        # The finding cards stay: a restore changes no finding.
        progress = f"Restoring {item} -> {target}"
        self.append_output(f"$ {progress} ...")
        try:
            result = await self._follow(
                progress, self.client.restore_backup(item, target), self.append_output)
        except Exception as e:
            self.display_error(f"Restore failed: {e}")
            return
        if result.get("ok"):
            if not result.get("output"):
                self.append_output(f"Restored {item} -> {target}")
            self.status_label.setText(f"✅ Restored {item} -> {target}")
        else:
            self.display_error(f"Restore failed: {result.get('output', '')[:200]}")

    async def apply_all_safe(self):
        # Preview -> explicit consent -> apply -> outcome report (issue #86).
        # The preview asks for the read authorization, the apply for manage.
        profile = self._default_profile()
        progress = "Preparing preview (authentication may be required)"
        self._begin_action(progress)
        try:
            plan = await self._follow(progress, self.client.preview(profile=profile),
                                      self.append_output)
        except Exception as e:
            self.display_error(f"Preview failed: {e}")
            return
        if plan.get("error"):
            self.display_error(f"Preview failed: {plan['error']}\n{plan.get('stderr', '')}")
            return
        # Hand over to sync context for the modal consent dialog (issue #122).
        QtCore.QTimer.singleShot(0, lambda: self._confirm_harden(plan, profile))

    def _confirm_harden(self, plan, profile):
        # The plan is shown in a scrollable view, visible without an extra
        # click, so the user sees every change before agreeing (issue #86).
        header, body = consent.harden_review_texts(plan)
        dlg = QtWidgets.QDialog(self)
        dlg.setWindowTitle("Confirm system changes")
        dlg.resize(680, 480)
        dlg_layout = QtWidgets.QVBoxLayout(dlg)
        dlg_layout.addWidget(QtWidgets.QLabel(header))
        plan_view = QtWidgets.QPlainTextEdit()
        plan_view.setReadOnly(True)
        plan_view.setPlainText(body)
        dlg_layout.addWidget(plan_view)
        buttons = QtWidgets.QDialogButtonBox(
            QtWidgets.QDialogButtonBox.StandardButton.Ok
            | QtWidgets.QDialogButtonBox.StandardButton.Cancel
        )
        buttons.button(QtWidgets.QDialogButtonBox.StandardButton.Ok).setText("Apply changes")
        buttons.accepted.connect(dlg.accept)
        buttons.rejected.connect(dlg.reject)
        dlg_layout.addWidget(buttons)
        # QDialog.exec() returns 1 (Accepted) or 0 (Rejected).
        if not dlg.exec():
            self.status_label.setText("Cancelled — nothing was changed.")
            return
        asyncio.create_task(self._apply_harden(profile))

    async def _apply_harden(self, profile):
        progress = "Applying (authentication may be required)"
        self._begin_action(progress)
        try:
            meta = await self._follow(progress, self.client.harden(profile=profile),
                                      self.append_output)
        except Exception as e:
            self.display_error(f"Harden failed: {e}")
            return
        findings = meta.get("findings", [])
        self.display_findings(findings, findings_logic.empty_view_message(meta))
        text, good = findings_logic.last_run_status(meta)
        self.status_label.setText(("✅ " if good else "") + text)
        QtCore.QTimer.singleShot(0, lambda: self._show_applied_report(meta))

    def _show_applied_report(self, meta):
        report = QtWidgets.QMessageBox(self)
        report.setWindowTitle("Applied changes — result")
        report.setText("The run finished. Review the outcome below.")
        report.setDetailedText(consent.format_applied(meta))
        report.exec()

    async def run_audit(self, action):
        """Run the quick or the full audit (audit_actions.QUICK or .FULL)."""
        self._begin_action(action.progress)
        try:
            meta = await self._follow(
                action.progress,
                self.client.audit(profile=self._default_profile(), quick=action.quick),
                self.append_output)
        except Exception as e:
            self.display_error(f"{action.name} failed: {e}")
            return
        findings = meta.get("findings", [])
        self.display_findings(findings, findings_logic.empty_view_message(meta))
        text, good = findings_logic.last_run_status(meta)
        self.status_label.setText(("✅ " if good else "") + text)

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
        if not os.path.exists(report_path):
            # Fall back to the backend report (issue #130).
            fallback = "/var/lib/linux-setup/reports/latest.md"
            if os.path.exists(fallback):
                report_path = fallback
            else:
                self.status_label.setText("Report not found — run an audit first.")
                return
        subprocess.run(["xdg-open", report_path])