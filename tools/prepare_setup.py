"""Compatibility entry point; one generator owns all retirement/guard logic."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
subprocess.run(["node", str(root / "tools" / "prepare_setup.mjs")], cwd=root, check=True)
