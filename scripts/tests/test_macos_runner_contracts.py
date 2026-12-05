from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]


class MacOSRunnerContractTests(unittest.TestCase):
    def test_app_delegate_does_not_call_super_did_finish_launching(self):
        app_delegate = (
            ROOT / "apps/wallpaper-flutter/macos/Runner/AppDelegate.swift"
        ).read_text(encoding="utf-8")
        # FlutterAppDelegate conforms to NSApplicationDelegate without implementing
        # -applicationDidFinishLaunching:; calling super throws at launch.
        self.assertNotIn("super.applicationDidFinishLaunching(", app_delegate)

    def test_main_window_supports_native_focus_and_visibility_sync(self):
        main_window = (
            ROOT / "apps/wallpaper-flutter/macos/Runner/MainFlutterWindow.swift"
        ).read_text(encoding="utf-8")
        uses_native_titled = ".titled" in main_window and ".fullSizeContentView" in main_window
        if not uses_native_titled and ".borderless" in main_window:
            self.assertRegex(main_window, r"override\s+var\s+canBecomeKey\s*:\s*Bool")
            self.assertRegex(main_window, r"override\s+var\s+canBecomeMain\s*:\s*Bool")
        self.assertIn("isWindowEffectivelyVisible", main_window)
        self.assertIn("syncWindowVisibility", main_window)
        self.assertNotRegex(
            main_window,
            r'case\s+"minimize":\s*\n\s*self\.miniaturize\(nil\)\s*\n\s*self\.notifyWindowVisibility\(false\)',
        )

    def test_info_plist_sets_still_display_and_bundle_name(self):
        plist = (
            ROOT / "apps/wallpaper-flutter/macos/Runner/Info.plist"
        ).read_text(encoding="utf-8")
        self.assertRegex(
            plist,
            r"<key>CFBundleDisplayName</key>\s*<string>Still</string>",
        )
        self.assertRegex(
            plist,
            r"<key>CFBundleName</key>\s*<string>Still</string>",
        )


if __name__ == "__main__":
    unittest.main()
