#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Loopback-only static preview; no publishing or external data access."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import argparse
import webbrowser

parser=argparse.ArgumentParser(description='Preview the local Sigman website')
parser.add_argument('--no-open',action='store_true',help='Do not open a browser')
args=parser.parse_args()
root=Path(__file__).resolve().parents[1]/'dist'
handler=partial(SimpleHTTPRequestHandler,directory=str(root))
with ThreadingHTTPServer(('127.0.0.1',0),handler) as server:
    url=f'http://127.0.0.1:{server.server_port}/'
    print('官网本地预览：'+url,flush=True)
    print('仅本机可访问，不会公开发布。保持此窗口打开；按 Control+C 退出。',flush=True)
    if not args.no_open:
        webbrowser.open(url,new=2)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print('\n预览已关闭。')
