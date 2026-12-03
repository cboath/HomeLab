#!/usr/bin/env python3
"""Kokoro text-to-speech for homelab-briefing. Text on stdin, wav out.
Run with the Kokoro venv's python (roles/briefing):
  echo "Hello" | /opt/kokoro/py/bin/python briefing-tts.py MODEL VOICES VOICE OUT.wav
"""
import sys

import soundfile as sf
from kokoro_onnx import Kokoro

model, voices, voice, out = sys.argv[1:5]
speed = float(sys.argv[5]) if len(sys.argv) > 5 else 1.0
samples, rate = Kokoro(model, voices).create(sys.stdin.read().strip(), voice=voice, speed=speed, lang="en-us")
sf.write(out, samples, rate)
