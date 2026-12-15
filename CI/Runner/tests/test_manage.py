import argparse
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import manage

class InstallTests(unittest.TestCase):
    def test_install_disables_startup_until_explicit_start(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory)
            with patch.object(manage,'CONFIG',Path(__file__).with_name('config.json')), patch.object(manage,'INSTALL',root/'app'), patch.object(manage,'PLIST',root/'agent.plist'), patch.object(manage.Path,'home',return_value=root), patch.object(manage.subprocess,'run') as run, patch.object(manage,'launch') as launch, patch.object(manage.argparse.ArgumentParser,'parse_args',return_value=argparse.Namespace(command='install')):
                run.return_value.returncode=1
                manage.main()
                launch.assert_called_once_with('disable',manage.TARGET)
                self.assertTrue((root/'app/service.py').is_file())
                self.assertTrue((root/'agent.plist').is_file())
                self.assertEqual((root/'app/config.json').read_bytes(),Path(__file__).with_name('config.json').read_bytes())

    def test_install_refuses_without_this_computers_config(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory)
            with patch.object(manage,'CONFIG',root/'config.json'), patch.object(manage,'INSTALL',root/'app'), patch.object(manage,'PLIST',root/'agent.plist'), patch.object(manage.subprocess,'run') as run, patch.object(manage,'launch') as launch, patch.object(manage.argparse.ArgumentParser,'parse_args',return_value=argparse.Namespace(command='install')), patch('sys.stderr'):
                with self.assertRaises(SystemExit):
                    manage.main()
                run.assert_not_called()
                launch.assert_not_called()
                self.assertFalse((root/'app').exists())

class BaseNameTests(unittest.TestCase):
    def test_allow_spaces_in_bases_only(self):
        import json
        import configuration
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory)/"config.json"
            config = json.loads(Path(__file__).with_name("config.json").read_text())
            lane = next(iter(config["projects"][0]["platforms"].values()))
            for name in ("Ubuntu Server", "Golden Gate"):
                lane["base"] = name
                target.write_text(json.dumps(config))
                configuration.load(target)
            for field, value in (("base", "../outside"), ("base", "-bad"), ("label", "unsafe label")):
                target.write_text(json.dumps(config))
                original = lane[field]
                lane[field] = value
                target.write_text(json.dumps(config))
                with self.assertRaises(ValueError):
                    configuration.load(target)
                lane[field] = original
