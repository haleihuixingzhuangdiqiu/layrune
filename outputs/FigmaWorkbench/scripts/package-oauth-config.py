#!/usr/bin/env python3
"""Copy a strict public-only deployment configuration into an unsigned app plist."""
import json
import plistlib
import sys
from pathlib import Path
from urllib.parse import urlsplit

KEYS = {'FigmanOAuthClientID', 'FigmanOAuthBrokerBaseURL', 'FigmanOAuthRedirectURL', 'FigmanOAuthAppKind'}

def validate(value):
    if not isinstance(value, dict) or set(value) != KEYS:
        raise ValueError('Exactly the four documented public OAuth keys are required; no secret fields are allowed.')
    if any(not isinstance(v, str) or not v or any(ord(c) < 33 or ord(c) > 126 for c in v) for v in value.values()):
        raise ValueError('Invalid public OAuth field format.')
    if value['FigmanOAuthAppKind'] not in ('public', 'private'):
        raise ValueError('OAuth app kind must be public or private.')
    for key in ['FigmanOAuthBrokerBaseURL', 'FigmanOAuthRedirectURL']:
        u = urlsplit(value[key])
        if u.scheme != 'https' or not u.hostname or u.username or u.password or u.query or u.fragment or u.port not in (None, 443):
            raise ValueError('OAuth service and redirect must use clean HTTPS URLs.')
    return value

def main():
    try:
        source = Path(sys.argv[1]).read_bytes()
        supplied = plistlib.loads(source) if source.startswith((b'<?xml', b'bplist')) else json.loads(source)
        metadata = validate(supplied)
        destination = Path(sys.argv[2])
        plist = plistlib.loads(destination.read_bytes())
        plist.update(metadata)
        destination.write_bytes(plistlib.dumps(plist))
    except Exception:
        # Never echo supplied config values or file contents; a rejected input may contain secrets.
        raise SystemExit('Invalid OAuth public configuration. Only the four documented public fields are accepted.')

if __name__ == '__main__':
    main()
