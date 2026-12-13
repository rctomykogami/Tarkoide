"""PyInstaller entrypoint wrapper for TARKOIDE Desktop 2.0."""

from tarkoide_ai.desktop_app import main

if __name__ == "__main__":
    raise SystemExit(main())
