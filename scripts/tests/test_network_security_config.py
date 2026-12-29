"""Static check: release/profile Android APKs forbid cleartext HTTP and user CAs."""

import pathlib
import unittest
import xml.etree.ElementTree as ET

ANDROID_NS = "{http://schemas.android.com/apk/res/android}"
APP_DIR = pathlib.Path(__file__).resolve().parents[2] / "android" / "app" / "src"
MAIN_MANIFEST = APP_DIR / "main" / "AndroidManifest.xml"
DEBUG_MANIFEST = APP_DIR / "debug" / "AndroidManifest.xml"
PROFILE_MANIFEST = APP_DIR / "profile" / "AndroidManifest.xml"
MAIN_NSC = APP_DIR / "main" / "res" / "xml" / "network_security_config.xml"
DEBUG_NSC = APP_DIR / "debug" / "res" / "xml" / "network_security_config.xml"
ALLOWED_DEBUG_HOSTS = {"localhost", "127.0.0.1", "10.0.2.2"}


class NetworkSecurityConfigTest(unittest.TestCase):
    def test_main_manifest_references_config_and_forbids_cleartext(self):
        root = ET.parse(MAIN_MANIFEST).getroot()
        app = root.find("application")
        self.assertIsNotNone(app)
        self.assertEqual(
            app.get(f"{ANDROID_NS}networkSecurityConfig"),
            "@xml/network_security_config",
        )
        self.assertNotEqual(app.get(f"{ANDROID_NS}usesCleartextTraffic"), "true")

    def test_other_manifests_do_not_enable_cleartext_or_override_config(self):
        for path in (DEBUG_MANIFEST, PROFILE_MANIFEST):
            root = ET.parse(path).getroot()
            app = root.find("application")
            if app is None:
                continue
            self.assertNotEqual(app.get(f"{ANDROID_NS}usesCleartextTraffic"), "true", path.name)
            self.assertIsNone(app.get(f"{ANDROID_NS}networkSecurityConfig"), path.name)

    def test_release_network_security_config_denies_cleartext_and_user_cas(self):
        root = ET.parse(MAIN_NSC).getroot()
        self.assertEqual(root.tag, "network-security-config")
        bases = root.findall("base-config")
        self.assertEqual(len(bases), 1)
        self.assertEqual(bases[0].get("cleartextTrafficPermitted"), "false")

        # No element in the release/profile config may permit cleartext.
        for elem in root.iter():
            self.assertNotEqual(elem.get("cleartextTrafficPermitted"), "true", elem.tag)

        # No debug overrides or domain exceptions in main/.
        self.assertEqual(root.findall("debug-overrides"), [])
        self.assertEqual(root.findall("domain-config"), [])

        # System CAs only; never trust user-installed certificates.
        certs = list(bases[0].findall("./trust-anchors/certificates"))
        self.assertEqual([c.get("src") for c in certs], ["system"])
        for cert in root.findall(".//certificates"):
            self.assertEqual(cert.get("src"), "system")

    def test_debug_override_limits_cleartext_to_loopback_only(self):
        root = ET.parse(DEBUG_NSC).getroot()
        self.assertEqual(root.tag, "network-security-config")
        bases = root.findall("base-config")
        self.assertEqual(len(bases), 1)
        self.assertEqual(bases[0].get("cleartextTrafficPermitted"), "false")
        for cert in root.findall(".//certificates"):
            self.assertEqual(cert.get("src"), "system")
        for dc in root.findall("domain-config"):
            if dc.get("cleartextTrafficPermitted") == "true":
                domains = {d.text.strip() for d in dc.findall("domain") if d.text}
                self.assertTrue(domains and domains.issubset(ALLOWED_DEBUG_HOSTS), domains)
                for d in dc.findall("domain"):
                    self.assertEqual(d.get("includeSubdomains"), "false")


if __name__ == "__main__":
    unittest.main()
