#!/usr/bin/env python3
"""Exhaust a small study-state model and show counterexamples to old shortcuts."""
from itertools import permutations, product
import json
from pathlib import Path
import re


def merge(history, batch):
    staged, inserted = history.copy(), []
    for event in batch:
        identity = event[0]
        if identity in staged and staged[identity] != event:
            return history, ()
        if identity not in staged:
            staged[identity] = event
            inserted.append(event)
    return staged, tuple(inserted)


def rotation(groups):
    return tuple(group[i] for i in range(max(map(len, groups), default=0))
                 for group in groups if i < len(group))


def ordered(events):
    return tuple(sorted(events, key=lambda event: (event[2], event[0])))


def apply(projected, new):
    result = projected.copy()
    for card in {event[1] for event in new}:
        old = projected.get(card, ())
        tail = ordered(event for event in new if event[1] == card)
        result[card] = old + tail if ordered(old[-1:] + tail[:1]) == old[-1:] + tail[:1] else ordered(old + tail)
    return result


def queue(cards, first, due, allowed, goal, start, end):
    total = sum(card in first for card in cards)
    today = sum(card in first and start <= first[card] < end for card in cards)
    eligible = tuple(card for card in cards if card not in first and card in allowed)
    needs_review = tuple(sorted((card for card in cards if card in due), key=due.get))
    return eligible[:max(0, min(20, max(1, goal)) - today)], needs_review, today, total


def check():
    cards = ('study', 'travel', 'work')
    ids = ('a', 'b', 'c', 'd')
    events = (
        ('a', 'study', 0, 'again'),
        ('b', 'study', 0, 'easy'),
        ('c', 'study', 1, 'good'),
        ('d', 'travel', 0, 'hard'),
    )
    counts = dict(queue=0, rotation=0, replay=0, transaction=0)

    for length, stamps, mask, goal in product((23, 24, 25), product(range(4), repeat=3),
                                              product((False, True), repeat=3), (-1, 1, 2, 20, 21)):
        mapping = (None, -1, 0, length)
        first = {card: mapping[stamp] for card, stamp in zip(cards, stamps) if stamp}
        first['retired'] = 0
        due = {card: (i % 2, card) for i, card in enumerate(cards) if card in first}
        allowed = {card for card, yes in zip(cards, mask) if yes}
        new, review, today, total = queue(cards, first, due, allowed, goal, 0, length)
        _, unfiltered_review, unfiltered_today, unfiltered_total = queue(
            cards, first, due, set(cards), goal, 0, length)
        assert today == stamps.count(2) == unfiltered_today
        assert total == sum(stamp != 0 for stamp in stamps) == unfiltered_total
        assert review == unfiltered_review
        expected = tuple(card for card in cards if card in allowed and card not in first)
        assert new == expected[:max(0, min(20, max(1, goal)) - today)]
        counts['queue'] += 1

    for sizes in product(range(4), repeat=3):
        groups = [tuple((group, i) for i in range(size)) for group, size in enumerate(sizes)]
        result = rotation(groups)
        assert set(result) == {card for group in groups for card in group}
        assert len(result) == sum(sizes)
        assert all([card for card in result if card[0] == group] == list(bucket)
                   for group, bucket in enumerate(groups))
        assert [i for _, i in result] == sorted(i for _, i in result)
        counts['rotation'] += 1

    for order, cuts in product(permutations(events), product((False, True), repeat=3)):
        projected, prefix, batch = {}, [], []
        for position, event in enumerate(order):
            batch.append(event)
            if position == 3 or cuts[position]:
                prefix.extend(batch)
                projected = apply(projected, batch)
                assert projected == {card: ordered(event for event in prefix if event[1] == card)
                                     for card in {event[1] for event in prefix}}
                counts['replay'] += 1
                batch = []

    conflict = ('a', 'study', 0, 'easy')
    domain = events + (conflict,)
    for base_mask in product((False, True), repeat=4):
        history = {event[0]: event for event, retain in zip(events, base_mask) if retain}
        for batch in product(domain, repeat=3):
            result, new = merge(history, batch)
            consistent = all(len({event for event in (*history.values(), *batch) if event[0] == identity}) <= 1
                             for identity in ids)
            if consistent:
                assert result == dict((event[0], event) for event in (*history.values(), *batch))
                assert {event[0] for event in new} == result.keys() - history.keys()
                assert len(new) == len(result) - len(history)
                assert merge(result, batch) == (result, ())
            else:
                assert result == history and not new
            counts['transaction'] += 1

    for day_length in (23, 25):
        next_midnight = day_length
        assert not (0 <= next_midnight < day_length) and 0 <= next_midnight <= day_length
    assert rotation([('a1', 'a2'), ('b1',)]) != ('a1', 'a2', 'b1')
    assert apply({'study': (events[1],)}, (events[0],))['study'] != (events[1], events[0])
    partially_written, _ = merge({}, (events[3],))
    transaction, _ = merge({}, (events[3], events[0], conflict))
    assert partially_written != transaction == {}

    legacy_keys = (
        'library librarian return read book classroom teacher homework exam assignment '
        'station train ticket platform luggage market discount cashier receipt refund doctor nurse appointment '
        'medicine recover office colleague meeting deadline report environment pollution recycle rubbish climate'
    ).split()
    root = Path(__file__).resolve().parents[1]
    deck = json.loads((root / 'Content/deck.json').read_text())
    current = {card['id'] for group in deck['groups'] for card in group['cards']}
    legacy_ids = {f'atlas.{key}.ex1' for key in legacy_keys}
    assert len(legacy_ids) == 35 and legacy_ids <= current
    restored = 0
    for mask in product((False, True), repeat=len(events)):
        backup = [list(event) for event, retain in zip(events, mask) if retain]
        original = {event[0]: tuple(event) for event in backup}
        for version, identity in product((1, 2), ('backup-id', 'é', 'e\u0301', '')):
            record = [identity, 'study', 2, 'hard']
            received = json.loads(json.dumps({'version': version, 'events': backup + [record]}))
            accepted = received['version'] == 1 and all(
                re.fullmatch(r'[A-Za-z0-9._-]{1,256}', key)
                for event in received['events'] for key in event[:2])
            assert accepted == (version == 1 and identity == 'backup-id')
            if accepted:
                batch = tuple(map(tuple, received['events']))
                imported, inserted = merge(original, batch)
                assert inserted == (tuple(record),)
                assert merge(imported, batch) == (imported, ())
            restored += 1
    counts['backup'] = restored
    counts['legacy_ids'] = len(legacy_ids)
    print("Checked bounded model:", ", ".join(f"{name}={count}" for name, count in counts.items()))
    print("Counterexamples: inclusive next midnight; grouping before rotation; append-only late replay; partial conflicting write.")


if __name__ == '__main__':
    check()
