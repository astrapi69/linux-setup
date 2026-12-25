# gui/app.py
import sys
import signal
import asyncio
from PySide6 import QtWidgets
import qasync
from .backend_client import BackendClient
from .main_window import MainWindow


def main():
    """
    Entry point for the Security Dashboard GUI.
    Sets up a qasync event loop so Qt + asyncio play nicely.
    """

    # Handle Ctrl+C gracefully
    signal.signal(signal.SIGINT, signal.SIG_DFL)

    app = QtWidgets.QApplication(sys.argv)
    # run() ends the program: it returns once the window is closed, and the
    # loop stops with it. By Qt's default the application would quit as soon
    # as the last window closes, before run() has noticed, and qasync would
    # raise "Event loop stopped before Future completed."
    app.setQuitOnLastWindowClosed(False)
    loop = qasync.QEventLoop(app)
    asyncio.set_event_loop(loop)

    client = BackendClient()

    async def run():
        try:
            await client.connect()
        except Exception as e:
            QtWidgets.QMessageBox.critical(
                None,
                "linux-setup GUI",
                "Cannot connect to the linux-setup daemon "
                "(org.astrapi.LinuxSetup1) on the system bus.\n\n"
                f"Reason: {e}\n\n"
                "The daemon is installed and started by:\n"
                "  sudo bash scripts/provision-security.sh harden\n\n"
                "Or start it manually from the installed tree (as root,\n"
                "dbus-next required):\n"
                "  cd /usr/local/lib/linux-setup && "
                "sudo venv/bin/python -m backend.linux_setupd",
            )
            return
        window = MainWindow(client)
        window.show()
        while window.isVisible():
            await asyncio.sleep(0.1)

    try:
        with loop:
            loop.run_until_complete(run())
    except KeyboardInterrupt:
        print("\nExiting gracefully...")
        sys.exit(0)


if __name__ == "__main__":
    main()