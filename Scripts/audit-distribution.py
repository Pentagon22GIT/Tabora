#!/usr/bin/env python3
"""Scan local distribution inputs. Never print matches, identities or credentials."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
ADDRESS = re.compile(rb'[A-Za-z0-9_.+%-]{1,100}@[A-Za-z0-9.-]{1,150}\.[A-Za-z]{2,32}\b')
ALLOWED = re.compile(rb'(?:[\w.+-]+@users\.noreply\.github\.com|noreply@github\.com)', re.I)
SECRET = re.compile(rb'-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----|\b(?:gh[pousr]_[a-zA-Z0-9]{30,}|github_pat_[a-zA-Z0-9_]{50,})\b')

def inspect_text(raw):
    if SECRET.search(raw) or any(not ALLOWED.fullmatch(m[0]) for m in ADDRESS.finditer(raw)):
        raise ValueError('private data')

# Match contiguous ASCII code units at any byte alignment. Removing NULs
# from a whole Mach-O file would join unrelated strings across sections.
WIDE = [re.compile(rb'(?:[ -~]' + padding + rb'){5,}[ -~]') for padding in (b'\0', b'\0\0\0')]

# Check the prefix even when the account name contains non-ASCII characters.
HOME_PREFIXES = tuple(('/Users' + '/').encode(enc) for enc in
                      ('utf-8', 'utf-16le', 'utf-16be', 'utf-32le', 'utf-32be'))

def inspect(data):
    if any(prefix in data for prefix in HOME_PREFIXES):
        raise ValueError('local user path')
    inspect_text(data)
    if b'\0' not in data:
        return
    for width, pattern in zip((2, 4), WIDE):
        # Start and end at printable bytes for either byte order.
        for match in pattern.finditer(data):
            inspect_text(match[0][::width])

def check_file(path):
    if path.is_symlink() or path.suffix.lower() in {'.key', '.p12', '.p8', '.pfx', '.pem', '.mobileprovision'}:
        raise ValueError('private or linked file')
    inspect(os.fsencode(path.name))
    if path.is_dir():
        for child in path.iterdir():
            check_file(child)
    else:
        inspect(path.read_bytes())

def git(*args):
    return subprocess.check_output(['git', '-C', ROOT, *args], stderr=subprocess.DEVNULL)

def audit(args):
    if args.repo:
        for line in git('log','--format=%ae%n%ce','HEAD').splitlines():
            if not ALLOWED.fullmatch(line): raise ValueError('commit identity')
        inspect(git('log','--format=%an%n%cn%n%B','HEAD'))
        for entry in git('ls-files','--cached','--others','--exclude-standard','-z').split(b'\0'):
            if entry: check_file(ROOT / os.fsdecode(entry))
        if args.tag:
            email = git('for-each-ref', '--format=%(taggeremail:trim)', 'refs/tags/'+args.tag).strip()
            if not ALLOWED.fullmatch(email): raise ValueError('tag identity')
            inspect(git('cat-file', 'tag', args.tag))
    for path in args.paths:
        check_file(Path(path))
    if args.stdin: inspect(sys.stdin.buffer.read())

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--repo', action='store_true')
    parser.add_argument('--tag')
    parser.add_argument('--stdin', action='store_true')
    parser.add_argument('paths', nargs='*')
    try:
        audit(parser.parse_args())
    except Exception as exc:
        print('Privacy check stopped:', str(exc) if type(exc) is ValueError else 'unreadable input', file=sys.stderr)
        sys.exit(1)
