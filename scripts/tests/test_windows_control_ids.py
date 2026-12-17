"""Catch main-window ID collisions during CI lint, before the native Windows build."""
import re
import unittest
from pathlib import Path

HEADER = Path(__file__).resolve().parents[2] / "Sources/CWindowsSupport/WindowsWindowInternal.hpp"


class WindowsControlIDTests(unittest.TestCase):
    def test_explicit_main_window_control_ids_are_unique(self):
        owners = {}
        for declaration in re.findall(r"\bconstexpr\s+int\s+([^;]+);", HEADER.read_text(encoding="utf-8")):
            for name, value in re.findall(r"\b(\w+ID)\s*=\s*(\d+)\b", declaration):
                identifier = int(value)
                self.assertNotIn(identifier, owners, f"{name} and {owners.get(identifier)} both use {identifier}")
                owners[identifier] = name
        self.assertIn("settingsHistoryHintID", owners.values())
