"""Settings dialog (issue #88).

General tab: user-level settings, saved directly to the user store.
System tab: system-level settings via the D-Bus daemon; changes show
old -> new and require explicit confirmation before SetSettings
(polkit then authenticates — issue #86 flow).
"""

import asyncio
import json

from PySide6 import QtWidgets, QtCore

from backend.storage import settings as settings_store
from . import settings_logic


class SettingsDialog(QtWidgets.QDialog):
    def __init__(self, client, parent=None):
        super().__init__(parent)
        self.client = client
        self.setWindowTitle("Settings")
        self.resize(560, 480)
        self.user = settings_store.user_store()
        # None until the daemon returned the system settings; while it is
        # None the System tab shows no values and saves nothing.
        self.system_values = None

        layout = QtWidgets.QVBoxLayout(self)
        self.tabs = QtWidgets.QTabWidget()
        layout.addWidget(self.tabs)

        self._build_general_tab()
        self._build_system_tab()

        buttons = QtWidgets.QDialogButtonBox(
            QtWidgets.QDialogButtonBox.StandardButton.Save
            | QtWidgets.QDialogButtonBox.StandardButton.Cancel
        )
        buttons.accepted.connect(self.save)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)

        asyncio.create_task(self._load_system())

    def _build_general_tab(self):
        tab = QtWidgets.QWidget()
        form = QtWidgets.QFormLayout(tab)
        self.w_profile = QtWidgets.QComboBox()
        self.w_profile.addItems(["desktop", "server", "minimal"])
        self.w_profile.setCurrentText(self.user.get("profile.default"))
        form.addRow("Default profile", self.w_profile)
        self.w_refresh = QtWidgets.QSpinBox()
        self.w_refresh.setRange(5, 3600)
        self.w_refresh.setValue(self.user.get("gui.refresh_interval_sec"))
        form.addRow("Refresh interval (s)", self.w_refresh)
        self.w_auto_open = QtWidgets.QCheckBox("Open report after a run")
        self.w_auto_open.setChecked(self.user.get("report.auto_open"))
        form.addRow(self.w_auto_open)
        self.w_notify = QtWidgets.QCheckBox("Enable notifications")
        self.w_notify.setChecked(self.user.get("notifications.enabled"))
        form.addRow(self.w_notify)
        self.w_preview_ro = QtWidgets.QCheckBox("Preview before read-only actions")
        self.w_preview_ro.setChecked(self.user.get("consent.preview_readonly"))
        form.addRow(self.w_preview_ro)
        note = QtWidgets.QLabel(
            "Root changes always require preview, explicit consent and "
            "authentication — this cannot be disabled."
        )
        note.setWordWrap(True)
        form.addRow(note)
        self.tabs.addTab(tab, "General")

    def _build_system_tab(self):
        tab = QtWidgets.QWidget()
        form = QtWidgets.QFormLayout(tab)
        self.w_system_state = QtWidgets.QLabel(settings_logic.SYSTEM_LOADING)
        self.w_system_state.setWordWrap(True)
        form.addRow(self.w_system_state)
        self.w_updates = QtWidgets.QCheckBox("Automatic security updates")
        form.addRow(self.w_updates)
        self.w_timer = QtWidgets.QComboBox()
        self.w_timer.addItems(["daily-07:00", "weekly-sun-03:00"])
        form.addRow("Timer schedule", self.w_timer)
        self.w_mail = QtWidgets.QLineEdit()
        self.w_mail.setPlaceholderText(settings_logic.MAIL_RECIPIENT_HINT)
        form.addRow("Mail recipient", self.w_mail)
        self.w_allowlist = QtWidgets.QPlainTextEdit()
        self.w_allowlist.setPlaceholderText("One exe path or comm per line")
        form.addRow("Process allowlist", self.w_allowlist)
        self.w_listeners = QtWidgets.QPlainTextEdit()
        self.w_listeners.setPlaceholderText("One expected listener comm per line")
        form.addRow("Expected listeners", self.w_listeners)
        note = QtWidgets.QLabel("System changes need consent + authentication.")
        note.setWordWrap(True)
        form.addRow(note)
        # The fields take input only once the current values are shown.
        self._system_fields = (self.w_updates, self.w_timer, self.w_mail,
                               self.w_allowlist, self.w_listeners)
        for field in self._system_fields:
            field.setEnabled(False)
        self.tabs.addTab(tab, "System")

    async def _load_system(self):
        try:
            values = await self.client.get_settings()
        except Exception as e:
            # A refused or cancelled authentication arrives here as a D-Bus
            # error: say so instead of showing values that were not read.
            self.w_system_state.setText(settings_logic.system_load_failed(e))
            return
        self.system_values = values
        self.w_system_state.setVisible(False)
        for field in self._system_fields:
            field.setEnabled(True)
        self.w_updates.setChecked(self.system_values.get("updates.auto", True))
        self.w_timer.setCurrentText(self.system_values.get("timer.schedule", "daily-07:00"))
        self.w_mail.setText(self.system_values.get("mail.recipient", ""))
        self.w_allowlist.setPlainText(
            settings_logic.format_allowlist(self.system_values.get("process.allowlist", []))
        )
        self.w_listeners.setPlainText(
            settings_logic.format_allowlist(self.system_values.get("listeners.expected", []))
        )

    def _collect_system(self):
        return {
            "updates.auto": self.w_updates.isChecked(),
            "timer.schedule": self.w_timer.currentText(),
            "mail.recipient": self.w_mail.text().strip(),
            "process.allowlist": settings_logic.parse_allowlist(self.w_allowlist.toPlainText()),
            "listeners.expected": settings_logic.parse_allowlist(self.w_listeners.toPlainText()),
        }

    def save(self):
        # Sync context: the modal consent dialog must not run inside an
        # async task (qasync reentrancy crash, issue #122).
        # User-level: save directly (no root involved).
        self.user.set("profile.default", self.w_profile.currentText())
        self.user.set("gui.refresh_interval_sec", self.w_refresh.value())
        self.user.set("report.auto_open", self.w_auto_open.isChecked())
        self.user.set("notifications.enabled", self.w_notify.isChecked())
        self.user.set("consent.preview_readonly", self.w_preview_ro.isChecked())
        self.user.save()

        # System-level: consent with old -> new, then polkit-guarded writes.
        new_system = self._collect_system()
        changes = settings_logic.changed_keys(self.system_values, new_system)
        if not changes:
            self.accept()
            return
        summary = "\n".join(
            f"{k}: {json.dumps(old)} -> {json.dumps(new)}" for k, old, new in changes
        )
        box = QtWidgets.QMessageBox(self)
        box.setWindowTitle("Confirm system settings changes")
        box.setText("These system settings will change (authentication required):")
        box.setDetailedText(summary)
        box.setStandardButtons(
            QtWidgets.QMessageBox.StandardButton.Ok
            | QtWidgets.QMessageBox.StandardButton.Cancel
        )
        if box.exec() != QtWidgets.QMessageBox.StandardButton.Ok:
            return
        asyncio.create_task(self._apply_system(changes))

    async def _apply_system(self, changes):
        for key, _old, new in changes:
            try:
                self.system_values = await self.client.set_settings(key, new)
            except Exception as e:
                QtCore.QTimer.singleShot(0, lambda k=key, err=e: self._settings_error(k, err))
                return
        self.accept()

    def _settings_error(self, key, err):
        QtWidgets.QMessageBox.warning(self, "Settings", f"Failed to set {key}: {err}")
