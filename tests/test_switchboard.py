"""Tests for omarchy-webapp-switchboard and its launcher.

Everything runs in temporary directories with stub browsers and stub Omarchy
commands, so nothing touches the real desktop files or launches anything.
Run with: python3 -m unittest discover -s tests   (or tests/run.sh)
"""

import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(os.path.dirname(HERE), "bin")
CLI = os.path.join(BIN, "omarchy-webapp-switchboard")
LAUNCH = os.path.join(BIN, "webapp-switchboard-launch")


def load_module():
    loader = importlib.machinery.SourceFileLoader("switchboard", CLI)
    spec = importlib.util.spec_from_loader("switchboard", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


sb = load_module()


def desktop(exec_line, wm_class="chrome-example.com__-Default", extra=""):
    text = f"[Desktop Entry]\nVersion=1.0\nName=Example\nComment=Example\nExec={exec_line}\nTerminal=false\nType=Application\nIcon=example\nStartupNotify=true\n"
    if wm_class is not None:
        text += f"StartupWMClass={wm_class}\n"
    return text + extra


def changed_lines(before, after):
    b, a = before.splitlines(), after.splitlines()
    return sorted({l.split("=", 1)[0] for l in set(b) ^ set(a)})


class WindowClass(unittest.TestCase):
    URLS = [
        "https://youtube.com/", "https://maps.google.com", "https://platform.openai.com/home",
        "https://discord.com/channels/@me", "https://www.linkedin.com/feed/foryou/",
        "https://Example.COM/Path/x?y=1#z", "https://user@host.example:8443/a/b",
        "http://localhost:3000", "https://excel.cloud.microsoft/",
    ]

    def test_matches_omarchy_for_default_profile(self):
        tool = shutil.which("omarchy-webapp-window-class")
        if not tool:
            self.skipTest("omarchy-webapp-window-class not on PATH")
        for url in self.URLS:
            want = subprocess.run([tool, url], capture_output=True, text=True).stdout.strip()
            self.assertEqual(sb.window_class(url, ""), want, url)
            self.assertEqual(sb.window_class(url, "Default"), want, url)

    def test_profile_in_class(self):
        self.assertEqual(sb.window_class("https://platform.openai.com/home", "Profile 5"),
                         "chrome-platform.openai.com__home-Profile_5")
        self.assertEqual(sb.window_class("https://excel.cloud.microsoft/", "Profile 2"),
                         "chrome-excel.cloud.microsoft__-Profile_2")
        self.assertEqual(sb.window_class("https://x.com/", "My Work Profile"), "chrome-x.com__-My_Work_Profile")

    def test_browser_prefix(self):
        self.assertEqual(sb.window_class("https://x.com/", "Default", "brave"), "brave-x.com__-Default")


class ExecParsing(unittest.TestCase):
    def test_split_keeps_raw_and_decodes(self):
        toks = sb.split_exec('omarchy-launch-webapp "https://a.com/?q=%%20\\$x" "--profile-directory=Profile 5"')
        self.assertEqual([t[1] for t in toks], ["omarchy-launch-webapp", "https://a.com/?q=%20$x", "--profile-directory=Profile 5"])
        self.assertEqual(toks[1][0], '"https://a.com/?q=%%20\\$x"')

    def test_unterminated_quote(self):
        with self.assertRaises(sb.Fail):
            sb.split_exec('omarchy-launch-webapp "https://a.com')

    def test_unknown_launcher(self):
        with self.assertRaises(sb.Fail):
            sb.parse_exec("firefox https://a.com")

    def test_parse_forms(self):
        p = sb.parse_exec('omarchy-launch-webapp https://x.com/ "--profile-directory=Profile 5"')
        self.assertEqual((p["kind"], p["url"], p["profile"], p["browser"]), ("url", "https://x.com/", "Profile 5", ""))
        p = sb.parse_exec(f'{LAUNCH} --browser brave-browser.desktop --profile "Profile 1" --url "https://x.com/" --start-maximized')
        self.assertEqual((p["kind"], p["url"], p["profile"], p["browser"], p["extras"]),
                         ("url", "https://x.com/", "Profile 1", "brave-browser.desktop", ["--start-maximized"]))
        p = sb.parse_exec(f"{LAUNCH} --profile Default --handler omarchy-webapp-handler-hey %u")
        self.assertEqual((p["kind"], p["profile"], p["handler"]), ("handler", "Default", ["omarchy-webapp-handler-hey", "%u"]))


class Rewrite(unittest.TestCase):
    def check(self, before, browser, profile, exec_want, class_want, effective="chromium.desktop"):
        after = sb.rewrite(before, browser, profile, effective)
        lines = dict(l.split("=", 1) for l in after.splitlines() if "=" in l)
        self.assertEqual(lines["Exec"], exec_want)
        if class_want is None:
            self.assertNotIn("StartupWMClass", lines)
        else:
            self.assertEqual(lines["StartupWMClass"], class_want)
        self.assertTrue(set(changed_lines(before, after)) <= {"Exec", "StartupWMClass"}, changed_lines(before, after))
        # Idempotent: applying the same setting again changes nothing.
        self.assertEqual(sb.rewrite(after, browser, profile, effective), after)
        return after

    def test_quoted_url_profile_change(self):
        before = desktop('omarchy-launch-webapp "https://platform.openai.com/home" "--profile-directory=Profile 5"',
                         "chrome-platform.openai.com__home-Profile_5")
        self.check(before, "", "Profile 2",
                   'omarchy-launch-webapp "https://platform.openai.com/home" "--profile-directory=Profile 2"',
                   "chrome-platform.openai.com__home-Profile_2")

    def test_unquoted_url_kept_unquoted(self):
        before = desktop("omarchy-launch-webapp https://x.com/", "chrome-x.com__-Default")
        self.check(before, "", "Profile 5",
                   'omarchy-launch-webapp https://x.com/ "--profile-directory=Profile 5"', "chrome-x.com__-Profile_5")

    def test_profile_with_spaces(self):
        before = desktop("omarchy-launch-webapp https://x.com/", "chrome-x.com__-Default")
        self.check(before, "", "My Work Profile",
                   'omarchy-launch-webapp https://x.com/ "--profile-directory=My Work Profile"',
                   "chrome-x.com__-My_Work_Profile")
        self.check(before, "brave-browser.desktop", "My Work Profile",
                   f'{LAUNCH} --browser brave-browser.desktop --profile "My Work Profile" --url https://x.com/',
                   "brave-x.com__-My_Work_Profile")

    def test_default_profile(self):
        before = desktop('omarchy-launch-webapp https://youtube.com/ "--profile-directory=Profile 5"', "chrome-youtube.com__-Profile_5")
        self.check(before, "", "Default",
                   'omarchy-launch-webapp https://youtube.com/ "--profile-directory=Default"', "chrome-youtube.com__-Default")

    def test_clear(self):
        before = desktop('omarchy-launch-webapp "https://word.cloud.microsoft/" "--profile-directory=Profile 2"',
                         "chrome-word.cloud.microsoft__-Profile_2")
        self.check(before, "", "", 'omarchy-launch-webapp "https://word.cloud.microsoft/"', "chrome-word.cloud.microsoft__-Default")

    def test_clear_from_launcher_form(self):
        before = desktop(f'{LAUNCH} --browser brave-browser.desktop --profile "Profile 1" --url "https://x.com/"', "brave-x.com__-Profile_1")
        self.check(before, "", "", 'omarchy-launch-webapp "https://x.com/"', "chrome-x.com__-Default")

    def test_never_two_profile_flags(self):
        before = desktop('omarchy-launch-webapp https://x.com/ --profile-directory=Default "--profile-directory=Profile 5"')
        after = self.check(before, "", "Profile 3", 'omarchy-launch-webapp https://x.com/ "--profile-directory=Profile 3"',
                           "chrome-x.com__-Profile_3")
        self.assertEqual(after.count("--profile-directory"), 1)

    def test_other_browser_args_kept(self):
        before = desktop('omarchy-launch-webapp https://x.com/ --start-maximized "--profile-directory=Profile 5"')
        self.check(before, "", "Profile 1",
                   'omarchy-launch-webapp https://x.com/ --start-maximized "--profile-directory=Profile 1"', "chrome-x.com__-Profile_1")

    def test_special_characters_in_url_untouched(self):
        # As omarchy-webapp-install writes it: Exec-quoted \$, then file-escaped to \\$.
        before = desktop('omarchy-launch-webapp "https://a.com/?q=%%20\\\\$x"', "chrome-a.com__-Default")
        self.check(before, "", "Profile 5",
                   'omarchy-launch-webapp "https://a.com/?q=%%20\\\\$x" "--profile-directory=Profile 5"', "chrome-a.com__-Profile_5")
        p = sb.parse_exec(sb.file_unescape('omarchy-launch-webapp "https://a.com/?q=%%20\\\\$x"'))
        self.assertEqual(p["url"], "https://a.com/?q=%20$x")

    def test_missing_wm_class_is_added(self):
        before = desktop("omarchy-launch-webapp https://x.com/", None, extra="MimeType=x-scheme-handler/foo\n")
        after = self.check(before, "", "Profile 5", 'omarchy-launch-webapp https://x.com/ "--profile-directory=Profile 5"',
                           "chrome-x.com__-Profile_5")
        self.assertTrue(after.endswith("StartupWMClass=chrome-x.com__-Profile_5\n"))

    def test_actions_group_untouched(self):
        action = "\n[Desktop Action new]\nName=New\nExec=omarchy-launch-webapp https://x.com/new\n"
        before = desktop("omarchy-launch-webapp https://x.com/", "chrome-x.com__-Default", extra=action)
        after = sb.rewrite(before, "", "Profile 5", "chromium.desktop")
        self.assertTrue(after.endswith(action))
        self.assertLess(after.index("StartupWMClass"), after.index("[Desktop Action new]"))

    def test_handler_set_and_clear(self):
        before = desktop("omarchy-webapp-handler-hey %u", None, extra="MimeType=x-scheme-handler/mailto\n")
        after = self.check(before, "", "Profile 5", f'{LAUNCH} --profile "Profile 5" --handler omarchy-webapp-handler-hey %u', None)
        after = self.check(after, "brave-browser.desktop", "Default",
                           f"{LAUNCH} --browser brave-browser.desktop --profile Default --handler omarchy-webapp-handler-hey %u", None)
        self.check(after, "", "", "omarchy-webapp-handler-hey %u", None)

    def test_file_level_escapes_round_trip(self):
        before = desktop('omarchy-launch-webapp "https://a.com/x\\\\y"', "chrome-a.com_x\\\\y-Default")
        after = sb.rewrite(before, "", "", "chromium.desktop")
        self.assertIn('Exec=omarchy-launch-webapp "https://a.com/x\\\\y"', after)


class Cli(unittest.TestCase):
    """End to end with temp XDG dirs, a fake Local State and stub commands."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        t = self.tmp
        self.apps = os.path.join(t, "data", "applications")
        os.makedirs(self.apps)
        self.stub = os.path.join(t, "stub")
        os.makedirs(self.stub)
        self.log = os.path.join(t, "calls.log")
        for name in ("chromium", "brave"):
            self.write(os.path.join(self.stub, name), "#!/bin/sh\nexit 0\n", 0o755)
        self.write(os.path.join(self.stub, "omarchy-cmd-default-browser"), "#!/bin/sh\necho chromium.desktop\n", 0o755)
        for name in ("omarchy-launch-webapp", "omarchy-cmd-browser-handoff", "uwsm-app", "setsid"):
            self.write(os.path.join(self.stub, name),
                       f'#!/bin/bash\n{{ printf "%s" "{name}"; printf " [%s]" "$@"; echo; }} >>"{self.log}"\n', 0o755)
        sysapps = os.path.join(t, "sys", "applications")
        os.makedirs(sysapps)
        self.write(os.path.join(sysapps, "chromium.desktop"), "[Desktop Entry]\nExec=chromium %U\n")
        self.write(os.path.join(sysapps, "brave-browser.desktop"), "[Desktop Entry]\nExec=brave %U\n")
        cfg = os.path.join(t, "config")
        for d, profs in (("chromium", {"Default": "home", "Profile 2": "COS", "Profile 5": "miguel", "Profile 6": "miguel"}),
                         ("BraveSoftware/Brave-Browser", {"Default": "Person 1", "Profile 1": "Work"})):
            os.makedirs(os.path.join(cfg, d))
            self.write(os.path.join(cfg, d, "Local State"),
                       json.dumps({"profile": {"info_cache": {k: {"name": v} for k, v in profs.items()}}}))
        self.env = dict(os.environ,
                        PATH=f"{self.stub}:/usr/bin:/bin",
                        XDG_CONFIG_HOME=cfg, XDG_DATA_HOME=os.path.join(t, "data"),
                        XDG_DATA_DIRS=os.path.join(t, "sys"), XDG_STATE_HOME=os.path.join(t, "state"),
                        WEBAPP_SWITCHBOARD_NO_UPDATE_DB="1", WEBAPP_SWITCHBOARD_NO_RELOAD="1",
                        WEBAPP_SWITCHBOARD_DEFAULT_BINDINGS_DIR=os.path.join(t, "default-bindings"))
        self.env.pop("HYPRLAND_INSTANCE_SIGNATURE", None)
        os.makedirs(os.path.join(t, "default-bindings"))
        # The shape of Omarchy's default/hypr/bindings/applications.lua.
        self.write(os.path.join(t, "default-bindings", "applications.lua"), textwrap.dedent("""\
            o.bind("SUPER + SHIFT + N", "Editor", { omarchy = "editor" })
            if o.preinstalled_bindings_enabled() then
              o.bind("SUPER + SHIFT + A", "ChatGPT", { webapp = "https://chatgpt.com" })
              o.bind("SUPER + SHIFT + E", "Email", { webapp = "https://app.hey.com" })
              o.bind("SUPER + SHIFT + ALT + E", "New email", { webapp = "https://app.hey.com/messages/new?display=standalone&new_window=true" })
              o.bind("SUPER + SHIFT + ALT + G", "WhatsApp", { webapp = "https://web.whatsapp.com/", focus = true })
              o.bind("SUPER + SHIFT + X", "X", { webapp = "https://x.com/" })
              o.bind("SUPER + SHIFT + ALT + X", "X Post", { webapp = "https://x.com/compose/post" })
              -- o.bind("SUPER + SHIFT + W", "Word", { webapp = "https://word.cloud.microsoft/" })
            end
            """))
        self.write(os.path.join(self.stub, "omarchy-launch-or-focus"),
                   f'#!/bin/bash\necho "omarchy-launch-or-focus [$1]" >>"{self.log}"\nLAUNCH_COMMAND="$2"\neval exec $LAUNCH_COMMAND\n', 0o755)
        self.hypr = os.path.join(cfg, "hypr")
        self.bindings = os.path.join(self.hypr, "webapp-switchboard.lua")
        self.config = os.path.join(cfg, "omarchy", "webapp-switchboard.json")
        self.write(os.path.join(self.apps, "X.desktop"),
                   desktop('omarchy-launch-webapp https://x.com/ "--profile-directory=Profile 5"', "chrome-x.com__-Profile_5"))
        self.write(os.path.join(self.apps, "Word.desktop"),
                   desktop('omarchy-launch-webapp "https://word.cloud.microsoft/"', "chrome-word.cloud.microsoft__-Default"))
        self.write(os.path.join(self.apps, "HEY.desktop"),
                   desktop("omarchy-webapp-handler-hey %u", None, extra="MimeType=x-scheme-handler/mailto\n"))
        self.write(os.path.join(self.apps, "Files.desktop"), "[Desktop Entry]\nName=Files\nExec=nautilus\n")
        self.write(os.path.join(self.apps, "WhatsApp.desktop"),
                   desktop('omarchy-launch-webapp https://web.whatsapp.com/', "chrome-web.whatsapp.com__-Default"))

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def write(self, path, text, mode=0o644):
        with open(path, "w") as fh:
            fh.write(text)
        os.chmod(path, mode)

    def read(self, name):
        with open(os.path.join(self.apps, name + ".desktop")) as fh:
            return fh.read()

    def run_cli(self, *args, ok=True):
        r = subprocess.run([CLI, *args], capture_output=True, text=True, env=self.env)
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
        return r

    def listing(self):
        return {a["name"]: a for a in json.loads(self.run_cli("list", "--json").stdout)["apps"]}

    def test_list_finds_only_webapps(self):
        apps = self.listing()
        self.assertEqual(sorted(apps), ["HEY", "WhatsApp", "Word", "X"])
        self.assertEqual((apps["X"]["profile"], apps["X"]["profileName"], apps["X"]["status"]), ("Profile 5", "miguel", "unmanaged"))
        self.assertEqual(apps["HEY"]["kind"], "handler")
        self.assertEqual(apps["X"]["desktopId"], "X.desktop")

    def test_import_then_reapply_is_noop(self):
        self.run_cli("import")
        with open(self.config) as fh:
            self.assertEqual(json.load(fh)["apps"], {"X": {"profile": "Profile 5"}})
        before = self.read("X")
        self.assertEqual(self.run_cli("reapply", "--dry-run").stdout, "")
        self.run_cli("reapply")
        self.assertEqual(self.read("X"), before)

    def test_set_by_display_name_and_backup(self):
        self.run_cli("set", "word", "--profile", "COS")
        text = self.read("Word")
        self.assertIn('Exec=omarchy-launch-webapp "https://word.cloud.microsoft/" "--profile-directory=Profile 2"', text)
        self.assertIn("StartupWMClass=chrome-word.cloud.microsoft__-Profile_2", text)
        backups = os.path.join(self.tmp, "state", "omarchy", "webapp-switchboard", "backups")
        (stamp,) = os.listdir(backups)
        with open(os.path.join(backups, stamp, "Word.desktop")) as fh:
            self.assertNotIn("Profile 2", fh.read())
        self.assertEqual(self.listing()["Word"]["status"], "")

    def test_ambiguous_and_unknown_profile(self):
        r = self.run_cli("set", "Word", "--profile", "miguel", ok=False)
        self.assertIn("ambiguous", r.stderr)
        r = self.run_cli("set", "Word", "--profile", "Profile 9", ok=False)
        self.assertIn("no profile", r.stderr)
        self.assertNotIn("Profile", self.read("Word").split("Exec=")[1].splitlines()[0])

    def test_dry_run_changes_nothing(self):
        before = self.read("Word")
        r = self.run_cli("set", "Word", "--profile", "Profile 2", "--dry-run")
        self.assertIn('+Exec=omarchy-launch-webapp "https://word.cloud.microsoft/" "--profile-directory=Profile 2"', r.stdout)
        self.assertEqual(self.read("Word"), before)
        self.assertFalse(os.path.exists(self.config))

    def test_other_browser_and_back(self):
        self.run_cli("set", "X", "--browser", "brave", "--profile", "Work")
        text = self.read("X")
        self.assertIn(f"Exec={LAUNCH} --browser brave-browser.desktop --profile \"Profile 1\" --url https://x.com/", text)
        self.assertIn("StartupWMClass=brave-x.com__-Profile_1", text)
        self.assertEqual(self.listing()["X"]["browserName"], "Brave")
        # A profile that doesn't exist in the new browser must be given explicitly.
        r = self.run_cli("set", "X", "--browser", "chromium", ok=False)
        self.assertIn("doesn't exist", r.stderr)
        self.run_cli("clear", "X")
        self.assertIn("Exec=omarchy-launch-webapp https://x.com/\n", self.read("X"))
        with open(self.config) as fh:
            self.assertEqual(json.load(fh)["apps"], {})

    def test_drift_after_reinstall_and_reapply(self):
        self.run_cli("set", "Word", "--profile", "Profile 2")
        # omarchy-webapp-install rewrites the file without the profile.
        self.write(os.path.join(self.apps, "Word.desktop"),
                   desktop('omarchy-launch-webapp "https://word.cloud.microsoft/"', "chrome-word.cloud.microsoft__-Default"))
        self.assertEqual(self.listing()["Word"]["status"], "drift")
        self.run_cli("reapply")
        self.assertIn("--profile-directory=Profile 2", self.read("Word"))
        self.assertEqual(self.listing()["Word"]["status"], "")

    def test_handler_app(self):
        self.run_cli("set", "HEY", "--profile", "Profile 5")
        self.assertIn(f'Exec={LAUNCH} --profile "Profile 5" --handler omarchy-webapp-handler-hey %u', self.read("HEY"))
        self.assertNotIn("StartupWMClass", self.read("HEY"))
        self.run_cli("clear", "HEY")
        self.assertIn("Exec=omarchy-webapp-handler-hey %u\n", self.read("HEY"))

    def test_mode_kept(self):
        os.chmod(os.path.join(self.apps, "Word.desktop"), 0o755)
        self.run_cli("set", "Word", "--profile", "Profile 2")
        self.assertEqual(os.stat(os.path.join(self.apps, "Word.desktop")).st_mode & 0o777, 0o755)
        self.assertEqual([f for f in os.listdir(self.apps) if not f.endswith(".desktop")], [])

    # ---- key bindings

    def rebinds(self, enabled=True):
        """Run the generated file the way Hyprland would, with a stand-in o."""
        lua = shutil.which("lua") or shutil.which("luajit")
        if not lua:
            self.skipTest("no lua interpreter")
        harness = os.path.join(self.tmp, "harness.lua")
        self.write(harness, textwrap.dedent(f"""\
            o = {{}}
            function o.preinstalled_bindings_enabled() return {"true" if enabled else "false"} end
            function o.rebind(keys, description, command) print(keys .. "\\t" .. description .. "\\t" .. command) end
            dofile(arg[1])
            """))
        r = subprocess.run([lua, harness, self.bindings], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return {line.split("\t")[1]: (line.split("\t")[0], line.split("\t")[2]) for line in r.stdout.splitlines()}

    def press(self, command):
        open(self.log, "w").close()
        subprocess.run(["bash", "-c", command], env=self.env, check=True)
        with open(self.log) as fh:
            return fh.read()

    def test_bindings_are_opt_in(self):
        self.run_cli("set", "X", "--profile", "Profile 5")
        self.assertFalse(os.path.exists(self.bindings))
        r = self.run_cli("bindings")
        self.assertTrue(os.path.exists(self.bindings))
        self.assertIn('pcall(dofile, os.getenv("HOME") .. "/.config/hypr/webapp-switchboard.lua")', r.stdout)
        self.assertIn("first line", r.stdout)
        # Once bindings.lua loads it, the hint goes away.
        self.write(os.path.join(self.hypr, "bindings.lua"),
                   'pcall(dofile, os.getenv("HOME") .. "/.config/hypr/webapp-switchboard.lua")\n-- o.bind(...)\n')
        self.assertNotIn("first line", self.run_cli("bindings").stdout)

    def test_bindings_follow_settings(self):
        self.run_cli("set", "X", "--profile", "Profile 5")
        self.run_cli("set", "WhatsApp", "--profile", "Profile 2")
        self.run_cli("bindings")
        binds = self.rebinds()
        # Only bindings whose site has a configured app; ChatGPT, Email and the
        # commented-out Word binding are left to Omarchy.
        self.assertEqual(sorted(binds), ["WhatsApp", "X", "X Post"])
        self.assertEqual(binds["X"][0], "SUPER + SHIFT + X")
        self.assertEqual(self.press(binds["X"][1]), "omarchy-launch-webapp [https://x.com/] [--profile-directory=Profile 5]\n")
        self.assertEqual(self.press(binds["X Post"][1]),
                         "omarchy-launch-webapp [https://x.com/compose/post] [--profile-directory=Profile 5]\n")
        # launch-or-focus evals its launch command; the profile must survive that.
        self.assertEqual(self.press(binds["WhatsApp"][1]),
                         "omarchy-launch-or-focus [WhatsApp]\n"
                         "omarchy-launch-webapp [https://web.whatsapp.com/] [--profile-directory=Profile 2]\n")
        self.assertEqual(self.rebinds(enabled=False), {})

    def test_bindings_kept_in_line_and_dry_run(self):
        self.run_cli("bindings")
        self.assertEqual(self.rebinds(), {})
        r = self.run_cli("set", "HEY", "--profile", "Profile 5", "--dry-run")
        self.assertIn('+o.rebind("SUPER + SHIFT + E", "Email"', r.stdout)
        self.assertEqual(self.rebinds(), {})
        self.run_cli("set", "HEY", "--profile", "Profile 5")
        binds = self.rebinds()
        self.assertEqual(sorted(binds), ["Email", "New email"])
        self.assertEqual(self.press(binds["New email"][1]),
                         "omarchy-launch-webapp [https://app.hey.com/messages/new?display=standalone&new_window=true] [--profile-directory=Profile 5]\n")
        self.run_cli("set", "HEY", "--browser", "brave", "--profile", "Work")
        self.assertEqual(self.press(self.rebinds()["Email"][1]),
                         "omarchy-cmd-browser-handoff [brave] [--app=https://app.hey.com] [--profile-directory=Profile 1]\n")
        self.run_cli("clear", "HEY")
        self.assertEqual(self.rebinds(), {})

    def test_bindings_ambiguous_site_left_alone(self):
        self.write(os.path.join(self.apps, "X Compose.desktop"),
                   desktop('omarchy-launch-webapp https://x.com/compose/post', "chrome-x.com_compose_post-Default"))
        self.run_cli("set", "X", "--profile", "Profile 5")
        self.run_cli("set", "X Compose", "--profile", "Profile 2")
        self.run_cli("bindings")
        binds = self.rebinds()
        # Each exact URL goes to its own app.
        self.assertIn("Profile 5", binds["X"][1])
        self.assertIn("Profile 2", binds["X Post"][1])
        self.run_cli("clear", "X Compose")
        self.write(os.path.join(self.apps, "X Home.desktop"),
                   desktop('omarchy-launch-webapp https://x.com/home', "chrome-x.com_home-Default"))
        self.run_cli("set", "X Home", "--profile", "Profile 2")
        binds = self.rebinds()
        self.assertIn("Profile 5", binds["X"][1])          # exact match wins
        self.assertNotIn("X Post", binds)                  # two apps, two settings: left alone
        with open(self.bindings) as fh:
            self.assertIn("-- SUPER + SHIFT + ALT + X (X Post) left as is", fh.read())

    def test_list_shows_bindings_and_icons(self):
        self.run_cli("set", "X", "--profile", "Profile 5")
        data = json.loads(self.run_cli("list", "--json").stdout)
        apps = {a["name"]: a for a in data["apps"]}
        self.assertFalse(data["bindingsEnabled"])
        self.assertEqual(apps["X"]["icon"], "example")
        self.assertEqual([(b["keys"], b["description"], b["follows"]) for b in apps["X"]["bindings"]],
                         [("SUPER + SHIFT + X", "X", False), ("SUPER + SHIFT + ALT + X", "X Post", False)])
        # HEY's bindings are listed even though HEY has no setting.
        self.assertEqual([b["description"] for b in apps["HEY"]["bindings"]], ["Email", "New email"])
        self.assertEqual(apps["Word"]["bindings"], [])
        # Once the overrides are generated and loaded, X's bindings follow it.
        self.run_cli("bindings")
        self.write(os.path.join(self.hypr, "bindings.lua"),
                   'pcall(dofile, os.getenv("HOME") .. "/.config/hypr/webapp-switchboard.lua")\n')
        data = json.loads(self.run_cli("list", "--json").stdout)
        apps = {a["name"]: a for a in data["apps"]}
        self.assertTrue(data["bindingsEnabled"])
        self.assertTrue(all(b["follows"] for b in apps["X"]["bindings"]))
        self.assertFalse(any(b["follows"] for b in apps["HEY"]["bindings"]))

    def test_bindings_remove(self):
        self.run_cli("set", "X", "--profile", "Profile 5")
        self.run_cli("bindings")
        self.run_cli("bindings", "--remove")
        self.assertFalse(os.path.exists(self.bindings))
        self.run_cli("set", "X", "--profile", "Profile 2")
        self.assertFalse(os.path.exists(self.bindings))

    # ---- launcher

    def launch(self, *args):
        open(self.log, "w").close()
        r = subprocess.run([LAUNCH, *args], capture_output=True, text=True, env=self.env)
        with open(self.log) as fh:
            return r, fh.read()

    def test_launcher_default_browser_delegates(self):
        _, log = self.launch("--profile", "Profile 5", "--url", "https://x.com/")
        self.assertEqual(log, "omarchy-launch-webapp [https://x.com/] [--profile-directory=Profile 5]\n")

    def test_launcher_other_browser_hands_off(self):
        _, log = self.launch("--browser", "brave-browser.desktop", "--profile", "Profile 1", "--url", "https://x.com/")
        self.assertEqual(log, "omarchy-cmd-browser-handoff [brave] [--app=https://x.com/] [--profile-directory=Profile 1]\n")

    def test_launcher_rejects_bad_browser_id(self):
        r, log = self.launch("--browser", "../evil", "--url", "https://x.com/")
        self.assertEqual(r.returncode, 2)
        self.assertEqual(log, "")

    def test_handler_goes_through_shim(self):
        handler = os.path.join(self.stub, "omarchy-webapp-handler-test")
        self.write(handler, '#!/bin/bash\nexec omarchy-launch-webapp "https://app.example.com/compose?to=${1#mailto:}"\n', 0o755)
        _, log = self.launch("--profile", "Profile 5", "--handler", "omarchy-webapp-handler-test", "mailto:a@b.c")
        self.assertEqual(log, "omarchy-launch-webapp [https://app.example.com/compose?to=a@b.c] [--profile-directory=Profile 5]\n")
        _, log = self.launch("--browser", "brave-browser.desktop", "--handler", "omarchy-webapp-handler-test", "mailto:a@b.c")
        self.assertEqual(log, "omarchy-cmd-browser-handoff [brave] [--app=https://app.example.com/compose?to=a@b.c]\n")


if __name__ == "__main__":
    unittest.main()
