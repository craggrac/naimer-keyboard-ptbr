#!/usr/bin/env python3
"""Prints the UDID of an available iPhone simulator (`xcrun simctl list devices available --json` on stdin): the
newest iOS runtime, a Pro Max or Plus (the iPhone 13 Pro Max's 428-point class) when there is one. The tests size the
keyboard themselves, so any iPhone works; this only keeps the run on what the runner has installed."""
import json
import re
import sys


def main():
    devices = json.load(sys.stdin).get('devices', {})
    best = None
    for runtime, phones in devices.items():
        match = re.search(r'iOS-(\d+)(?:-(\d+))?', runtime)
        if not match:
            continue
        version = (int(match.group(1)), int(match.group(2) or 0))
        for phone in phones:
            if not phone.get('isAvailable', True) or not phone.get('name', '').startswith('iPhone'):
                continue
            large = 'Pro Max' in phone['name'] or 'Plus' in phone['name']
            rank = (version, large, phone['name'])
            if best is None or rank > best[0]:
                best = (rank, phone['udid'])
    if best is None:
        sys.exit('no available iPhone simulator')
    print('%s (iOS %d.%d)' % (best[0][2], *best[0][0]), file=sys.stderr)
    print(best[1])


if __name__ == '__main__':
    main()
