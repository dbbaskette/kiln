"""Read-only retry fixtures; no real network or credentials."""
from pathlib import Path
import tempfile
import subprocess
import unittest
from unittest.mock import patch,Mock
from controller import Service,LifecycleError
from configuration import load

class ReadRetryTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        config=load(Path(__file__).with_name('config.json'))
        self.service=Service(config['projects'][0],Path(self.tmp.name),config)
        self.service.stop=Mock();self.service.stop.wait.return_value=False
    def response(self,code,status=None):
        return subprocess.CompletedProcess([],code,b'{}',f'private-token private-url HTTP {status}'.encode() if status else b'')
    def test_transient_get_retry_returns_verified_success(self):
        with patch('controller.subprocess.run',side_effect=[self.response(1,502),self.response(0)]) as run:
            self.assertEqual(self.service.api('fixture'),{})
            self.assertEqual(run.call_count,2)
            self.assertTrue(all(call.kwargs['timeout'] <= 15 for call in run.call_args_list))
    def test_auth_denial_and_writes_are_never_replayed(self):
        for method,status in [('GET',403),('GET',401),('POST',502),('DELETE',503)]:
            with patch('controller.subprocess.run',return_value=self.response(1,status)) as run:
                with self.assertRaises(LifecycleError) as caught:self.service.api('fixture',method)
                self.assertEqual(run.call_count,1)
                self.assertIn('HTTP '+str(status),str(caught.exception))
                self.assertNotIn('private-',str(caught.exception))
    def test_read_retry_is_bounded_and_never_accepts_failed_responses(self):
        with patch('controller.subprocess.run',return_value=self.response(1,503)) as run:
            with self.assertRaises(LifecycleError):self.service.api('fixture')
            self.assertEqual(run.call_count,3)
        with patch('controller.subprocess.run',side_effect=subprocess.TimeoutExpired('fixture',1)) as run:
            with self.assertRaisesRegex(LifecycleError,'deadline exceeded: request'):self.service.api('fixture')
            self.assertEqual(run.call_count,3)
        self.service.stop.wait.return_value=True
        with patch('controller.subprocess.run',return_value=self.response(1,502)) as run:
            with self.assertRaisesRegex(LifecycleError,'Stopping'):self.service.api('fixture')
            self.assertEqual(run.call_count,1)

    def test_api_failure_identifies_endpoint_without_query_or_captured_text(self):
        with patch('controller.subprocess.run',side_effect=subprocess.TimeoutExpired('private-token',1)):
            with self.assertRaises(LifecycleError) as caught:
                self.service.api('repos/owner/repo/actions/runners?private-token=secret')
        self.assertIn('GET deadline exceeded: repos/owner/repo/actions/runners',str(caught.exception))
        self.assertNotIn('private-token',str(caught.exception))
        self.assertNotIn('secret',str(caught.exception))
