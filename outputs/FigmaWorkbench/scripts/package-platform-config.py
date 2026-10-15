#!/usr/bin/env python3
"""Validate and install public-only Figman account-service metadata before signing."""
import json
import os
import plistlib
import re
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit

KEYS = {'FigmanServiceURL', 'FigmanServiceEnvironment'}


def validate(value):
    if not isinstance(value, dict) or set(value) != KEYS:
        raise ValueError('Exactly the two documented public service keys are required.')
    if any(not isinstance(v, str) or not v or any(ord(c) < 33 or ord(c) > 126 for c in v) for v in value.values()):
        raise ValueError('Invalid public configuration field.')
    environment = value['FigmanServiceEnvironment']
    if environment not in ('test', 'production'):
        raise ValueError('Invalid environment.')
    raw = value['FigmanServiceURL']
    if len(raw) > 2048 or '\\' in raw or '%' in raw:
        raise ValueError('Invalid service origin.')
    url = urlsplit(raw)
    if not url.hostname or url.username is not None or url.password is not None or url.query or url.fragment or url.path not in ('', '/'):
        raise ValueError('Use a clean service origin without credentials, path, query or fragment.')
    if '?' in raw or '#' in raw:
        raise ValueError('Empty query or fragment delimiters are also forbidden.')
    if url.port is not None and not (1 <= url.port <= 65535):
        raise ValueError('Invalid port.')
    if not re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*', url.hostname.lower()):
        raise ValueError('Invalid host.')
    if url.scheme == 'http':
        if environment != 'test' or url.hostname.lower() not in ('127.0.0.1', 'localhost'):
            raise ValueError('HTTP requires an explicit loopback test environment.')
    elif url.scheme != 'https' or url.port not in (None, 443):
        raise ValueError('HTTPS on its standard port is required.')
    return {'FigmanServiceURL': urlunsplit((url.scheme, url.netloc.lower(), '', '', '')), 'FigmanServiceEnvironment': environment}


def main():
    try:
        if len(sys.argv) != 3:
            raise ValueError('Expected configuration and unsigned Info.plist paths.')
        source_path = Path(sys.argv[1])
        if source_path.stat().st_size > 16384:
            raise ValueError('Configuration is too large.')
        source = source_path.read_bytes()
        supplied = plistlib.loads(source) if source.startswith((b'<?xml', b'bplist')) else json.loads(source)
        metadata = validate(supplied)
        destination = Path(sys.argv[2])
        current = plistlib.loads(destination.read_bytes())
        current.update(metadata)
        fd, temporary = tempfile.mkstemp(prefix='.figman-info-', dir=destination.parent)
        try:
            with os.fdopen(fd, 'wb') as output:
                output.write(plistlib.dumps(current))
            os.chmod(temporary, destination.stat().st_mode & 0o777)
            os.replace(temporary, destination)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
    except Exception:
        # Never print paths, values, secrets, or rejected source content.
        raise SystemExit('Invalid platform public configuration. Only FigmanServiceURL and FigmanServiceEnvironment are accepted.')


if __name__ == '__main__':
    main()
