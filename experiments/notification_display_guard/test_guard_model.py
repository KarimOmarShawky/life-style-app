"""In-memory display-guard model; not Android, persistence, or production code."""
import threading
import unittest
from dataclasses import dataclass


@dataclass(frozen=True)
class Session:
    owner: str
    generation: str


class GuardModel:
    def __init__(self):
        self.lock = threading.Lock()
        self.current = None
        self.visible = set()

    def transition(self, session):
        with self.lock:
            # Synthetic model assumes all old account notifications can be removed.
            self.current = session
            self.visible.clear()

    def deliver(self, session, marker, entered=None, proceed=None):
        with self.lock:
            if session is None or self.current is None or session != self.current:
                return False
            if entered is not None:
                entered.set()
                if not proceed.wait(2):
                    raise TimeoutError('test synchronization failed')
            self.visible.add(marker)  # models notify, not a real OS call
            return True


class GuardModelTests(unittest.TestCase):
    def setUp(self):
        self.guard = GuardModel()
        self.a1 = Session('A', '1')
        self.b = Session('B', '2')
        self.a2 = Session('A', '3')
        self.guard.transition(self.a1)

    def test_old_alarm_rejected_after_switch_b_still_works(self):
        self.guard.transition(self.b)
        self.assertFalse(self.guard.deliver(self.a1, 'old'))
        self.assertTrue(self.guard.deliver(self.b, 'new'))
        self.assertEqual(self.guard.visible, {'new'})

    def test_returning_to_a_does_not_authorize_old_session(self):
        self.guard.transition(self.b)
        self.guard.transition(self.a2)
        self.assertFalse(self.guard.deliver(self.a1, 'old'))
        self.assertTrue(self.guard.deliver(self.a2, 'new'))

    def test_missing_state_or_owner_fails_closed(self):
        self.assertFalse(self.guard.deliver(None, 'unknown'))
        self.guard.transition(None)
        self.assertFalse(self.guard.deliver(self.b, 'unknown'))

    def test_transition_clears_already_visible_in_model(self):
        self.assertTrue(self.guard.deliver(self.a1, 'old'))
        self.guard.transition(self.b)
        self.assertEqual(self.guard.visible, set())

    def test_transition_during_notify_serializes_and_clears_old(self):
        entered, proceed, done = threading.Event(), threading.Event(), threading.Event()
        errors = []
        def deliver():
            try:
                self.guard.deliver(self.a1, 'old', entered, proceed)
            except Exception as error:
                errors.append(error)
        def transition():
            self.guard.transition(self.b)
            done.set()
        first = threading.Thread(target=deliver)
        second = threading.Thread(target=transition)
        first.start()
        try:
            self.assertTrue(entered.wait(2))
            second.start()
            self.assertFalse(done.wait(.05))
        finally:
            proceed.set()
            first.join(2)
            if second.ident is not None:
                second.join(2)
        self.assertFalse(first.is_alive())
        self.assertFalse(second.is_alive())
        self.assertFalse(errors)
        self.assertTrue(done.is_set())
        self.assertEqual(self.guard.visible, set())
        self.assertFalse(self.guard.deliver(self.a1, 'late'))
        self.assertTrue(self.guard.deliver(self.b, 'new'))


if __name__ == '__main__':
    unittest.main()
