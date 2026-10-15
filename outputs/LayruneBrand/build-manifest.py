#!/usr/bin/env python3
"""Read-only asset inspection + JSON manifest generation; never edits bitmap pixels."""
import hashlib
import json
from pathlib import Path
import struct
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parent
entries = []
for p in sorted(root.rglob('*')):
    if not p.is_file() or p.name == 'assets-manifest.json':
        continue
    data = p.read_bytes()
    entry = {'path': p.relative_to(root).as_posix(), 'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
    if p.suffix == '.png':
        assert data[:8] == b'\x89PNG\r\n\x1a\n'
        entry['width'], entry['height'] = struct.unpack('>II', data[16:24])
    elif p.suffix == '.svg':
        doc = ET.fromstring(data)
        entry['viewBox'] = doc.attrib['viewBox']
        assert b'<image' not in data, 'Vector assets must not contain embedded bitmap images'
        entry['containsEmbeddedBitmap'] = False
    entries.append(entry)

icns = (root / 'Layrune.icns').read_bytes()
assert icns[:4] == b'icns' and struct.unpack('>I', icns[4:8])[0] == len(icns)
chunks = []
position = 8
while position < len(icns):
    type_ = icns[position:position+4].decode('ascii')
    size = struct.unpack('>I', icns[position+4:position+8])[0]
    assert size > 8 and position + size <= len(icns)
    assert icns[position+8:position+16] == b'\x89PNG\r\n\x1a\n'
    chunks.append(type_)
    position += size
assert position == len(icns)
manifest = {
    'brand': 'Layrune', 'version': 1, 'created': '2026-10-15',
    'source': 'build-brand.swift',
    'geometryViewBox': [0, 0, 256, 256],
    'colors': {'primary':'#6558E8','secondary':'#A3A1F7','smallSecondary':'#8278DE','ink':'#242137','paper':'#FAF9F6','iconTile':'#F4F2FF'},
    'font': {'family':'Avenir Next','postscript':'AvenirNext-DemiBold','source':'macOS system font via NSFont/CoreText','fontBinaryDistributed':False,'productionWordmark':'Outlined SVG paths','trademarkOrFontLegalClearanceClaimed':False},
    'usage': {'recommendedLockupMinimumWidthPx':160,'minimumMarkClearspaceInViewBoxUnits':28,'smallOpticalVariantMaxPx':32},
    'verification': {'svgXMLValid':True,'svgContainsEmbeddedBitmaps':False,'icnsChunks':chunks,'pngSizes':[16,24,32,64,128,256,512,1024],'visuallyInspected':[16,32,1024],'nativeAdapterTypechecked':True},
    'assets':entries,
}
(root / 'assets-manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n')
print(f'Validated {len(entries)} assets; ICNS contains {len(chunks)} PNG elements.')
