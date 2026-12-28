"""Offline tests for same-profile Wi-Fi address recovery. No network I/O."""
import runpy
import unittest
from pathlib import Path


POLICY = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'mac' / 'policy.py'))
gateway_unresolved = POLICY['gateway_unresolved']
AutoLease = POLICY['AutoLease']


class GatewayEvidence(unittest.TestCase):
    machine = dict(Nic='en3', Gateway='192.168.88.1')
    header = 'Neighbor                Address             Expire(O) Expire(I) Netif Refs\n'
    peer = '192.168.88.10  3c:e:15:6:9d:93       2m42s      1m20s    en3    1\n'
    live = '192.168.88.1   6:ab:11:32:5:2c       4m         49s      en3    1\n'
    incomplete = '192.168.88.1   (incomplete)           5s         expired  en3    1\n'
    expired = '192.168.88.1   6:ab:11:32:5:2c       expired    expired  en3    1\n'

    def test_no_entry_for_this_gateway_and_interface(self):
        native = 'Neighbor                Linklayer Address Expire(O) Expire(I)          Netif Refs Prbs\n'
        self.assertTrue(gateway_unresolved(self.machine, native + self.peer))
        self.assertFalse(gateway_unresolved(self.machine, native + self.live))
        # A similarly prefixed address or another interface cannot resolve it.
        for rows in ('', self.peer, self.live.replace('en3', 'en30')):
            with self.subTest(rows=rows):
                self.assertTrue(gateway_unresolved(self.machine, self.header + rows))
        self.assertTrue(gateway_unresolved(self.machine, self.header.replace(' ', '\t') + self.peer))

    def test_explicit_unresolved_or_both_directions_expired(self):
        for row in (self.incomplete, self.expired):
            with self.subTest(row=row):
                self.assertTrue(gateway_unresolved(self.machine, self.header + row + self.peer))

    def test_live_partial_expiry_and_ambiguous_gateway(self):
        for row in (self.live, self.live.replace('4m', 'expired'),
                    self.live.replace('49s', 'expired'), self.live.replace('4m', 'permanent'),
                    self.live + self.incomplete, self.expired + self.live,
                    self.expired.replace('6:ab:11:32:5:2c', 'invalid')):
            with self.subTest(row=row):
                self.assertFalse(gateway_unresolved(self.machine, self.header + row))

    def test_unknown_output_is_not_evidence_of_absence(self):
        for raw in (None, '', '   ', 'arp: interface unavailable', '\ufffd\ufffd\ufffd',
                    self.incomplete, self.expired, self.header + '192.168.88.1 (incomplete)',
                    self.header + self.peer.replace('192.168.88.10', 'not-an-ip'),
                    self.header + self.peer * 20000):
            with self.subTest(length=len(raw) if raw is not None else None):
                self.assertFalse(gateway_unresolved(self.machine, raw))


class AutoLeaseSequence(unittest.TestCase):
    key = ('profile-a', 'en3', 'lease-a')
    other = ('profile-a', 'en3', 'lease-b')

    def arm(self, state, at=100, reason='unreachable', missing=False):
        self.assertFalse(state.observe(self.key, reason, missing, at))
        self.assertTrue(state.observe(self.key, reason, missing, at + 5))

    def test_each_local_failure_can_trigger_once(self):
        for reason in ('unreachable', 'address', 'route'):
            with self.subTest(reason=reason):
                state = AutoLease()
                self.assertFalse(state.consume(self.key, 99))
                self.arm(state, reason=reason)
                self.assertTrue(state.consume(self.key, 106))
                self.assertFalse(state.consume(self.key, 106))

    def test_tcp_timeout_needs_consecutive_missing_gateway_evidence(self):
        state = AutoLease()
        for moment, missing in ((100, False), (105, False), (110, True), (115, False), (120, True)):
            self.assertFalse(state.observe(self.key, 'tcp_timeout', missing, moment))
        self.assertTrue(state.observe(self.key, 'tcp_timeout', True, 125))
        self.assertTrue(state.consume(self.key, 126))

    def test_unrelated_failure_breaks_streak_and_cancels_pending_renewal(self):
        for reason in ('ssh_timeout', 'tcp_refused', 'tcp_reset', 'auth_denied',
                       'host_key', 'limit_hint', 'dns', 'guard', 'recheck', 'cancelled', ''):
            with self.subTest(reason=reason):
                state = AutoLease()
                self.arm(state)
                self.assertFalse(state.observe(self.key, reason, True, 106))
                self.assertFalse(state.consume(self.key, 107))
                self.assertFalse(state.observe(self.key, 'unreachable', True, 108))

    def test_lease_identity_change_resets_counter_and_prevents_stale_request(self):
        state = AutoLease()
        self.assertFalse(state.observe(self.key, 'route', True, 100))
        self.assertFalse(state.observe(self.other, 'route', True, 105))
        self.assertTrue(state.observe(self.other, 'route', True, 110))
        self.assertFalse(state.consume(self.key, 111))
        self.assertFalse(state.consume(self.other, 112))

    def test_unknown_key_or_unconfirmed_timeout_cannot_trigger(self):
        for key, reason, missing in (((), 'route', True), (self.key, 'tcp_timeout', None),
                                     (self.key, 'tcp_timeout', 'unknown')):
            with self.subTest(key=key, reason=reason, missing=missing):
                state = AutoLease()
                for moment in (100, 105, 110):
                    self.assertFalse(state.observe(key, reason, missing, moment))
                self.assertFalse(state.consume(key, 111))

    def test_out_of_order_observations_are_not_combined(self):
        state = AutoLease()
        self.assertFalse(state.observe(self.key, 'route', True, 102))
        self.assertFalse(state.observe(self.key, 'route', True, 101))
        state.reset()
        self.arm(state)
        self.assertFalse(state.consume(self.key, 104))

    def test_failure_window_and_consumption_deadlines(self):
        state = AutoLease()
        self.assertFalse(state.observe(self.key, 'address', False, 100))
        self.assertFalse(state.observe(self.key, 'address', False, 146))
        self.assertTrue(state.observe(self.key, 'address', False, 191))
        self.assertTrue(state.consume(self.key, 206))
        state = AutoLease()
        self.arm(state)
        self.assertFalse(state.consume(self.key, 120.01))

    def test_recovery_clears_counter_and_pending_request(self):
        state = AutoLease()
        self.arm(state)
        state.reset()
        self.assertFalse(state.consume(self.key, 106))
        self.arm(state, 107)

    def test_manual_or_automatic_attempt_cools_down_even_after_recovery(self):
        for manual in (False, True):
            with self.subTest(manual=manual):
                state = AutoLease()
                self.arm(state)
                if manual:
                    state.renewed(106)
                else:
                    self.assertTrue(state.consume(self.key, 106))
                self.assertFalse(state.consume(self.key, 107))
                state.reset()
                self.assertFalse(state.observe(self.key, 'unreachable', True, 155))
                self.assertFalse(state.observe(self.key, 'unreachable', True, 165.99))
                self.assertFalse(state.consume(self.key, 165.99))
                state.reset()
                self.arm(state, 166)
                self.assertTrue(state.consume(self.key, 171))


if __name__ == '__main__':
    unittest.main()
