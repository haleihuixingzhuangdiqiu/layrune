#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Checks links, IDs, metadata, files, and synthetic export boundaries."""
from pathlib import Path
from html.parser import HTMLParser
from urllib.parse import urlparse, unquote
import argparse, json, zipfile, re

parser=argparse.ArgumentParser()
parser.add_argument('--allow-missing-video-assets', action='store_true', help='Report pending media without treating the staging check as final verification')
args=parser.parse_args()

ROOT=Path(__file__).resolve().parents[1]/'dist'

class Page(HTMLParser):
    def __init__(self):
        super().__init__(); self.ids=set(); self.duplicates=[]; self.refs=[]; self.lang=None; self.h1=0; self.noindex=False; self.images=[]; self.title=False; self.videos=[]; self.tracks=[]
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if a.get('id'):
            if a['id'] in self.ids: self.duplicates.append(a['id'])
            self.ids.add(a['id'])
        if tag=='html': self.lang=a.get('lang')
        if tag=='h1': self.h1+=1
        if tag=='title': self.title=True
        if tag=='meta' and a.get('name')=='robots': self.noindex='noindex' in a.get('content','')
        if tag=='img': self.images.append(a)
        if tag=='video': self.videos.append(a)
        if tag=='track': self.tracks.append(a)
        for key in ['href','src','poster','data-src','data-desktop-src','data-mobile-src','data-desktop-poster','data-mobile-poster']:
            if key in a: self.refs.append(a[key])

pages={}
errors=[]
pending_media=set()
for file in sorted(ROOT.glob('*.html')):
    p=Page(); p.feed(file.read_text(encoding='utf-8')); pages[file]=p
    if p.lang!='zh-CN' or p.h1!=1 or not p.title or not p.noindex: errors.append(f'{file.name}: invalid language/heading/title/noindex')
    if p.duplicates: errors.append(f'{file.name}: duplicate IDs: {p.duplicates}')
    if any('alt' not in img for img in p.images): errors.append(f'{file.name}: missing image alt')
    if any(brand in file.read_text(encoding='utf-8').lower() for brand in ['sigman', 'figman', '候选品牌']): errors.append(f'{file.name}: stale candidate brand')
    for video in p.videos:
        if any(key in video for key in ['src','autoplay','loop','controls']) or video.get('preload') != 'none': errors.append(f'{file.name}: video loads, moves or shows empty controls before explicit play')
        if not all(key in video for key in ['playsinline','aria-label','poster','data-desktop-src','data-mobile-src']): errors.append(f'{file.name}: missing accessible media variants')
    for track in p.tracks:
        if 'src' in track or track.get('kind') != 'captions' or not track.get('data-src'): errors.append(f'{file.name}: invalid on-demand caption track')
checked=0
for file,p in pages.items():
    for ref in p.refs:
        u=urlparse(ref)
        if u.scheme or u.netloc: continue
        if u.path == '/account':
            if not (ROOT.parents[1]/'FigmaWorkbench/platform/public/index.html').is_file(): errors.append('Missing integrated account page')
            checked+=1; continue
        target=(file.parent / unquote(u.path)).resolve() if u.path else file
        if not target.is_relative_to(ROOT.resolve()): errors.append(f'{file.name}: asset escapes the website root: {ref}'); continue
        if target.is_dir(): target=target/'index.html'
        if not target.is_file():
            if args.allow_missing_video_assets and u.path.startswith('assets/videos/'):
                pending_media.add(u.path)
            else: errors.append(f'{file.name}: missing {ref}')
            continue
        if u.fragment and target in pages and unquote(u.fragment) not in pages[target].ids: errors.append(f'{file.name}: missing anchor {ref}')
        checked+=1
js=(ROOT/'assets/site.js').read_text(encoding='utf-8')
for forbidden in ['fetch(', 'XMLHttpRequest', 'WebSocket', 'sendBeacon(', 'eval(', 'document.write(']:
    if forbidden in js: errors.append('Unexpected external/eval API: '+forbidden)
for required in ['IntersectionObserver', "visibilitychange", 'video.pause()', "playButton.addEventListener('click'", 'video.controls = true', "video.addEventListener('error'", 'track.src = track.dataset.src']:
    if required not in js: errors.append('Missing media behavior: '+required)
for caption in (ROOT/'assets/videos').glob('*.vtt'):
    if not caption.read_text(encoding='utf-8').lstrip().startswith('WEBVTT'): errors.append(f'{caption.name}: invalid WebVTT header')
with zipfile.ZipFile(ROOT/'assets/example-handoff.zip') as z:
    if z.testzip(): errors.append('Synthetic sample ZIP is damaged')
    report=json.loads(z.read('example-handoff/capture-report.json'))
    if report.get('synthetic') is not True or report.get('isRealFigmaExport') is not False: errors.append('Export provenance missing')
    if any(name.startswith('/') or '..' in Path(name).parts for name in z.namelist()): errors.append('Unsafe archive paths')
for file in ROOT.rglob('*'):
    if file.is_file() and file.suffix in ['.html','.js','.css','.json','.svg','.txt']:
        text=file.read_text(encoding='utf-8')
        private_patterns = [r'https?://(?:www\.)?figma\.com/(?:design|file)/[A-Za-z0-9]{20,}',
                            r'/Users/[^/\s]+/', r'codex-clipboard', r'🟡\s*iCC']
        if any(re.search(pattern, text) for pattern in private_patterns):
            errors.append(f'{file.name}: private source marker found')
print(json.dumps({'html_pages':len(pages),'local_links_assets_checked':checked,'synthetic_export_checked':True,'on_demand_video_markup_checked':True,'pending_media':sorted(pending_media),'complete':not errors and not pending_media,'errors':errors},ensure_ascii=False,indent=2))
raise SystemExit(bool(errors))
