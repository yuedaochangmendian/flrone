#!/usr/bin/env python3
"""Authoritative overlay sync: the target must end up with exactly the overlay's
files, not the union of every overlay version ever applied.

cp -R can only add and overwrite. A file the overlay drops therefore survives in
an incremental checkout, and for an action file its registered handler stays
alive — the built core keeps answering an action the source no longer declares.
A hand-maintained retirement list fixed that one file at a time and silently
missed the next one.

This records what the overlay installed and prunes exactly those paths that the
current overlay no longer carries. Files that belong to the upstream checkout
are never touched: only paths a previous overlay run wrote are candidates.
"""
import os
import sys


def overlay_files(root):
    out = set()
    for base, _dirs, files in os.walk(root):
        for name in files:
            rel = os.path.relpath(os.path.join(base, name), root)
            out.add(rel.replace(os.sep, '/'))
    return out


def main():
    if len(sys.argv) != 4:
        sys.exit('usage: sync-overlay.py <overlay-root> <target-root> <manifest>')
    overlay, target, manifest = sys.argv[1:4]
    current = overlay_files(overlay)
    previous = set()
    if os.path.isfile(manifest):
        with open(manifest, encoding='utf-8') as handle:
            previous = {line.strip() for line in handle if line.strip()}
    stale = sorted(previous - current)
    removed = []
    for rel in stale:
        path = os.path.join(target, rel.replace('/', os.sep))
        if os.path.isfile(path):
            os.remove(path)
            removed.append(rel)
    os.makedirs(target, exist_ok=True)
    for rel in sorted(current):
        src = os.path.join(overlay, rel.replace('/', os.sep))
        dst = os.path.join(target, rel.replace('/', os.sep))
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        with open(src, 'rb') as handle:
            payload = handle.read()
        # Only rewrite when the bytes differ: an unchanged file keeps its mtime,
        # so the build's input hash does not churn on every apply.
        if os.path.isfile(dst):
            with open(dst, 'rb') as handle:
                if handle.read() == payload:
                    continue
        with open(dst, 'wb') as handle:
            handle.write(payload)
    with open(manifest, 'w', encoding='utf-8', newline='\n') as handle:
        handle.write('\n'.join(sorted(current)) + '\n')
    print('overlay sync: %d file(s), %d retired' % (len(current), len(removed)))
    for rel in removed:
        print('  retired ' + rel)


if __name__ == '__main__':
    main()
