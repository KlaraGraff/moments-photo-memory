#!/usr/bin/env python3
"""Drop the window-size keys that app launches pile up in the app's
defaults on the owner's Mac (account macci, CI only).

macOS stores a window's frame and its split view's column widths under
keys like "NSWindow Frame ..." and "NSSplitView Subview Frames
SwiftUI.WindowGroup<...>". Thousands of test launches left 4,601 of them,
the domain passed 4 MB, and from 12-06 09:37 macOS refused every write to
it, so every test that writes UserDefaults.standard failed with
"Attempting to store >= 4194304 bytes".

Every other key stays (the daily check sets MomentsPhotoReplica here). It
prints only counts and sizes, never key names or values.

  trim_app_defaults.py [domain]    default com.momentsphotomemory.Moments
"""
import plistlib, subprocess, sys, tempfile

DOMAIN = 'com.momentsphotomemory.Moments'
WINDOW_KEYS = ('NSWindow Frame ', 'NSSplitView Subview Frames ')


def window_key(key):
    return key.startswith(WINDOW_KEYS)


def trimmed(values):
    """(the values to keep, how many keys go)."""
    keep = {k: v for k, v in values.items() if not window_key(k)}
    return keep, len(values) - len(keep)


def export(domain):
    done = subprocess.run(['defaults', 'export', domain, '-'], capture_output=True)
    if done.returncode != 0 or not done.stdout:
        return None
    return done.stdout


def main(argv):
    domain = argv[1] if len(argv) > 1 else DOMAIN
    raw = export(domain)
    if raw is None:
        print(f'{domain}: no saved settings')
        return 0
    values = plistlib.loads(raw)
    keep, gone = trimmed(values)
    print(f'{domain}: {len(values)} keys, {len(raw) / 1e6:.2f} MB; {gone} window-size keys to drop')
    if not gone:
        return 0
    with tempfile.NamedTemporaryFile(suffix='.plist') as f:
        f.write(plistlib.dumps(keep, fmt=plistlib.FMT_BINARY))
        f.flush()
        subprocess.run(['defaults', 'import', domain, f.name], check=True)
    after = export(domain) or b''
    left = [k for k in (plistlib.loads(after) if after else {}) if window_key(k)]
    # If import merged instead of replacing, delete the keys one by one.
    for key in left:
        subprocess.run(['defaults', 'delete', domain, key], capture_output=True)
    after = export(domain) or b''
    count = len(plistlib.loads(after)) if after else 0
    print(f'{domain}: now {count} keys, {len(after) / 1e6:.2f} MB')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
