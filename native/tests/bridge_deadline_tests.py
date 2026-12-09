#!/usr/bin/env python3
import sys
import time
import unittest
from bridge_smoke import Engine

class DeadlineTests(unittest.TestCase):
    def child(self, source):
        return Engine('.', executable=[sys.executable, '-u', '-c', source], timeout=0.15)
    def test_silent_and_partial_frames_are_bounded_and_reaped(self):
        for prefix in ['', 'print(\'{"ok":true\', end="", flush=True);']:
            engine = self.child('import time;' + prefix + 'time.sleep(20)')
            started = time.monotonic()
            with self.assertRaisesRegex(TimeoutError, 'load'):
                engine.send('load')
            self.assertLess(time.monotonic() - started, 3)
            self.assertIsNotNone(engine.process.poll())
            engine.close()
    def test_eof_and_malformed_have_distinct_diagnostics(self):
        for source, error in [('pass', EOFError), ('print("bad")', ValueError)]:
            engine = self.child(source)
            with self.assertRaises(error): engine.send('load')
            engine.close()
    def test_success(self):
        engine = self.child('import sys;sys.stdin.readline();print(\'{"ok":true}\')')
        self.assertTrue(engine.ok('load')['ok'])
        engine.close()

if __name__ == '__main__': unittest.main()
