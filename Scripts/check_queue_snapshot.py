#!/usr/bin/env python3
"""Bounded equivalence check for an indexed study queue, not a Swift/FSRS test."""

from dataclasses import dataclass
from itertools import product


@dataclass(frozen=True)
class Card:
    id: str
    topic: str
    level: str


@dataclass(frozen=True)
class Snapshot:
    new: tuple
    due: tuple
    learned_today: int
    total_learned: int
    eligible_new: int
    next_due: int | None


def matches(card, choice):
    topic, level = choice
    return (not topic or topic == card.topic) and (not level or level == card.level)


def reference(cards, history, now, day, choice, goal):
    known = [(card.id, *history[card.id]) for card in cards if card.id in history]
    unseen = tuple(card.id for card in cards if card.id not in history and matches(card, choice))
    today = sum(day[0] <= first < day[1] for _, first, _ in known)
    room = max(0, max(1, min(20, goal)) - today)
    due = sorted((stamp, key) for key, _, stamp in known if stamp is not None and stamp <= now)
    future = [stamp for _, _, stamp in known if stamp is not None and stamp > now]
    return Snapshot(unseen[:room], tuple(key for _, key in due), today, len(known),
                    len(unseen), min(future, default=None))


class Index:
    def __init__(self, cards):
        self.by_id = {card.id: card for card in cards}
        assert len(self.by_id) == len(cards)
        self.buckets = {}
        for card in cards:
            for key in (("", ""), (card.topic, ""), ("", card.level), (card.topic, card.level)):
                self.buckets.setdefault(key, []).append(card.id)

    def snapshot(self, history, now, day, choice, goal):
        available = self.buckets.get(choice, ())
        today = learned = matching = 0
        due = []
        next_due = None
        for key, (first, stamp) in history.items():
            card = self.by_id.get(key)
            if card is None:
                continue
            learned += 1
            today += day[0] <= first < day[1]
            matching += matches(card, choice)
            if stamp is None:
                continue
            if stamp <= now:
                due.append((stamp, key))
            elif next_due is None or stamp < next_due:
                next_due = stamp
        new = []
        remaining = max(0, max(1, min(20, goal)) - today)
        eligible = len(available) - matching
        if remaining and eligible:
            for key in available:
                if key not in history:
                    new.append(key)
                    if len(new) == remaining:
                        break
        due.sort()
        return Snapshot(tuple(new), tuple(key for _, key in due), today, learned,
                        eligible, next_due)


def check():
    # Different deck and ID orders; repeated facet bucket; missing bucket; tied due dates.
    cards = (Card("z", "travel", "A1"), Card("a", "travel", "A1"), Card("m", "art", "B2"))
    choices = tuple(product(("", "travel", "art", "missing"), ("", "A1", "B2", "C2")))
    # Units are hours relative to a local day boundary. The symbolic arithmetic
    # deliberately assumes neither 24-hour calendar days nor actual FSRS dates.
    windows = ((0, 23), (0, 25))
    states = (None, (-1, -1), (-1, 0), (0, 1), (1, 1), (1, 2), (23, 25), (25, 25), (0, None))
    goals = (-3, 1, 2, 3, 20, 99)
    cases = 0
    for ordered in (cards, tuple(reversed(cards))):
        index = Index(ordered)
        for entries in product(states, repeat=len(ordered)):
            history = {card.id: entry for card, entry in zip(ordered, entries) if entry is not None}
            # Alternate insertion order and inject a retired card due at the
            # smallest future instant in the first query.
            history = {"retired": (-1, 1), **dict(reversed(tuple(history.items())))}
            for day, choice, goal in product(windows, choices, goals):
                for now in (0, 1, 2, day[1] - 1):
                    expected = reference(ordered, history, now, day, choice, goal)
                    found = index.snapshot(history, now, day, choice, goal)
                    assert found == expected, (ordered, history, now, day, choice, goal, found, expected)
                    cases += 1
    assert cases == 1_119_744

    assert Index(()).snapshot({"retired": (0, 1)}, 0, (0, 23), ("", ""), 5) == Snapshot((), (), 0, 0, 0, None)
    index = Index(cards)
    # Counterexample: scanning history instead of catalogue wakes at 1, where
    # only a retired card is due; the actual queue does not change there.
    history = {"retired": (-1, 1), "z": (-1, 2)}
    before = index.snapshot(history, 0, (0, 23), ("art", "B2"), 3)
    assert before.next_due == 2 and not before.due
    assert index.snapshot(history, 1, (0, 23), ("art", "B2"), 3) == before
    at_due = index.snapshot(history, 2, (0, 23), ("art", "B2"), 3)
    assert at_due.due == ("z",) and at_due.next_due is None
    # It would be invalid to reuse at_due after the clock rolled back to 1,
    # even though it is still the same local day and at_due has no future due date.
    assert at_due != index.snapshot(history, 1, (0, 23), ("art", "B2"), 3)
    print(f"Checked {cases:,} indexed snapshots against the catalogue-scan oracle.")
    print("Counterexamples preserved: retired-card wakeups and same-day clock rollback.")


if __name__ == "__main__":
    check()
