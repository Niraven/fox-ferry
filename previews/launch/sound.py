"""Render the two Fox Ferry launch mixes. Usage: python3 sound.py OUTPUT_DIRECTORY.

All sounds are synthesized at 48 kHz. The optional ffmpeg executable measures
integrated loudness during mastering. No input recordings or network needed.
"""
import argparse
from array import array
import math
from pathlib import Path
import random
import re
import shutil
import subprocess
import sys
import wave

RATE = 48000
SECONDS = 16
N = RATE * SECONDS
TAU = math.tau


def smooth(t):
    t = min(1., max(0., t))
    return t*t*(3.-2.*t)


class Harbor:
    def __init__(self):
        self.left = array("f", [0.]) * N
        self.right = array("f", [0.]) * N
        self.rng = random.Random(12907)

    def add(self, offset, signal, pan, gain=1.):
        start = round(offset * RATE)
        angle = (1.+pan)*math.pi/4.
        left, right = math.cos(angle)*gain, math.sin(angle)*gain
        for i, value in enumerate(signal):
            index = i+start
            if index >= N:
                break
            self.left[index] += value*left
            self.right[index] += value*right

    def mallet(self, when, midi, velocity, pan=0., duration=1.7, soft=False):
        frequency = 440.*2**((midi-69)/12)
        attack = .015 if soft else .006
        partials = [(1., 1., .60), (2.001, .16, .25), (3.99, .20, .085),
                    (6.17, .034, .055)]
        signal = array("f")
        for i in range(int(RATE*duration)):
            t = i/RATE
            envelope = smooth(t/attack)*smooth((duration-t)/.11)
            sample = sum(weight*math.exp(-t/decay)*math.sin(TAU*frequency*ratio*t)
                         for ratio, weight, decay in partials)
            signal.append(sample*envelope*velocity)
        self.add(when, signal, pan)
        # Two short stereo returns give the wooden instrument a small room.
        self.add(when+.057, signal, -pan-.10, .12)
        self.add(when+.103, signal, pan+.13, .055)

    def texture(self, when, duration, level, pan, material):
        slow = mid = fast = previous = 0.
        phase = self.rng.random()*TAU
        signal = array("f")
        for i in range(round(duration*RATE)):
            t = i/RATE
            white = self.rng.uniform(-1.,1.)
            slow += .009*(white-slow)
            mid += .085*(white-mid)
            fast += .44*(white-fast)
            if material == "air":
                env = smooth(t/.75)*smooth((duration-t)/1.4)
                body = (.70+.21*math.sin(.64*t+phase)+.09*math.sin(1.47*t))*slow
            elif material == "wake":
                env = smooth(t/(duration*.31))*smooth((duration-t)/(duration*.55))
                body = .50*(mid-slow)+.60*slow+.09*(fast-mid)
                body *= .71+.23*math.sin(t*7.3+phase)+.06*math.sin(13.1*t)
            elif material == "paper":
                env = smooth(t/.028)*smooth((duration-t)/.09)
                fold = (.49+.31*math.sin(25*t+phase)+.17*math.sin(91*t))**2
                body = fold*(fast-mid)+.45*max(0.,abs(white-previous)-1.44)*white
            else:  # spring and switch contact
                env = smooth(t/.0014)*math.exp(-t/.009)
                body = .68*(white-mid)+.32*math.sin(TAU*(1200*t-1700*t*t))
            previous = white
            signal.append(body*env*level)
        self.add(when, signal, pan)

    def render(self):
        self.texture(0.,16.,.16,-.74,"air")
        self.texture(0.,16.,.15,.71,"air")
        # A sparse D6/9 motif opens as a call and answers in the upper register.
        notes = [
            (.11,50,.18,-.18),(.30,57,.10,.22),(.55,66,.13,-.05),
            (1.31,69,.11,.20),(1.86,64,.10,-.10),
            (3.13,54,.14,-.22),(3.31,61,.08,.13),(3.63,66,.10,.20),
            (4.66,59,.13,-.18),(4.83,66,.10,.08),(5.09,69,.10,.23),
            (5.89,73,.10,.16),(6.54,71,.10,-.12),
            (7.14,57,.12,-.22),(7.34,64,.085,.14),
            (9.10,74,.14,-.06),(9.23,78,.085,.18),
            (10.17,66,.085,.13),(10.86,61,.07,-.15),
            (12.82,50,.11,-.18),(13.07,57,.08,.20),(13.36,64,.085,-.04),
            (13.83,66,.09,.21),(14.39,69,.065,-.12),
        ]
        for when, midi, level, pan in notes:
            self.mallet(when,midi,level,pan,duration=1.95,soft=when>=12.8)
        # Subtle switch down/up pair, three passing washes, two folds and a seal.
        self.texture(2.60,.073,.25,-.11,"click")
        self.texture(2.67,.05,.083,-.06,"click")
        for when,length,loud,pan in [(4.01,1.71,.19,-.62),(4.91,1.97,.22,-.05),
                                      (5.87,1.83,.19,.59)]:
            self.texture(when,length,loud,pan,"wake")
        for when,length,loud,pan in [(7.51,.32,.23,-.17),(7.93,.43,.255,.13),
                                      (8.48,.17,.18,.05)]:
            self.texture(when,length,loud,pan,"paper")
        self.texture(8.66,.052,.10,.03,"click")


def encode(score, destination, width, gain):
    samples = array("h")
    for i,(left,right) in enumerate(zip(score.left,score.right)):
        middle, side = (left+right)*.5, (left-right)*width*.5
        fade = smooth((N-i-1)/(RATE*.44))
        for v in (middle+side,middle-side):
            samples.append(round(max(-1.,min(1.,v*gain*fade))*32767))
    if sys.byteorder != "little":
        samples.byteswap()
    with wave.open(str(destination),"wb") as out:
        out.setparams((2,2,RATE,0,"NONE","not compressed"))
        out.writeframes(samples.tobytes())


def measure(path):
    result = subprocess.run(["ffmpeg","-nostats","-hide_banner","-i",str(path),"-af",
                             "ebur128=peak=true","-f","null","-"],
                            capture_output=True,text=True,check=True)
    summary = result.stderr.rsplit("Summary:",1)[-1]
    loud = re.search(r"I:\s*([\d.-]+) LUFS",summary)
    peak = re.search(r"Peak:\s*([\d.-]+) dBFS",summary)
    return float(loud[1]),float(peak[1])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory",type=Path)
    folder = parser.parse_args().directory
    folder.mkdir(parents=True,exist_ok=True)
    score = Harbor()
    score.render()
    for cut, width in (("wide",1.),("vertical",.58)):
        path = folder/f"sound-{cut}.wav"
        encode(score,path,width,1.)
        if shutil.which("ffmpeg"):
            integrated, peak = measure(path)
            gain_db = min(-18.-integrated,-1.8-peak)
            encode(score,path,width,10**(gain_db/20.))
            level, true_peak = measure(path)
            print(f"{path.name}  {level:.1f} LUFS  {true_peak:.1f} dBTP",flush=True)


if __name__ == "__main__":
    main()
