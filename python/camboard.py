#!/usr/bin/env python3
"""Backwards-compatible entry point. Prefer: python -m camboard."""

from camboard.app import main

if __name__ == "__main__":
    raise SystemExit(main())
