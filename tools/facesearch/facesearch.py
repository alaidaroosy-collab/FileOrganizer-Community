#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""FO Face Search entry point (kept at this path because the FO app runs it). The code lives in the `fsearch` package.

  index  [roots…]        read new/changed photos and videos into the local archive (incremental, automatic when run again)
  query  --refs a b c    1–5 photos of a person → ranked matches + a picture report
  stats | backup | migrate-db | verify | doctor | forget | tag
Everything is local; face fingerprints are biometric data and never leave this Mac (never in git).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fsearch.cli import main                       # noqa: E402
from fsearch.indexer import worker                 # noqa: E402,F401  (pool workers import this module as __main__)
from fsearch.engine import init_engine             # noqa: E402,F401

if __name__ == "__main__":
    main()
