#!/usr/bin/env python3
"""Made-up dictations for DictationSegmentE2ETests: several voices, pauses, soft endings, noise.

Usage: make_dictation_clips.py <output folder> [--no-repeats]   (macOS: needs `say` and `afconvert`)

Each clip is 16 kHz mono 16-bit, with the spoken words beside it in a .txt file. The same command
always makes the same clips on one Mac. By default a long clip can say a sentence twice, which the
engine's own merge of long audio can take for one; with --no-repeats every sentence is said once.
"""
import array
import os
import random
import re
import subprocess
import sys
import wave

VOICES = ["Samantha", "Daniel", "Karen", "Moira", "Rishi"]
SECONDS = [3, 10, 20, 40, 80, 120]
# name, pause between clauses in ms (None: none beyond the voice's own), words a minute, noise dBFS
STYLES = [("steady", (150, 450), 175, None), ("thinking", (500, 1400), 170, -58), ("rushed", None, 230, -50)]

SENTENCES = """
Good morning everyone, | I wanted to follow up on the plan we discussed last week.
The first shipment arrives on Tuesday | and the second one should be here before Friday.
Please move the budget review to the afternoon | because the finance team is travelling in the morning.
I think we should keep the blue version | and drop the other two colours for now.
Can you send me the updated numbers | when you have a minute?
The library closes at six | so we need to return the books before then.
We tested the new pump for three hours | and it stayed below forty degrees the whole time.
My sister is bringing bread and cheese | and I will make a large pot of soup.
If the train is late again | just start the meeting without me.
The garden needs water every second day | especially the tomatoes near the fence.
Let us print fifty copies of the short guide | and only ten of the long one.
There was a small crack in the left window | but the frame itself looks fine.
I would rather spend an extra day on testing | than fix the same problem twice.
Remember to charge both batteries | and pack the long cable for the camera.
The new schedule has four classes on Monday | and none on Wednesday.
She asked whether the contract covers repairs | and I said I would check.
Nobody has used the old printer since March | so we can give it away.
Turn left after the bakery | and you will see a green door on your right.
The results were better than I expected | although the third group was very small.
Write down the serial number first | then open the back cover with the small screwdriver.
We agreed on a price of twelve hundred | including delivery and installation.
The children finished the puzzle before lunch | and asked for a harder one.
I will call the hotel tonight | and ask about a room with a view of the lake.
Most of the feedback was about the menu | which people found hard to read.
""".strip().splitlines()


# Only for --no-repeats, which needs more of them.
MORE = """
The museum opens a new room next month | with maps from the coast.
Our neighbour painted the fence white | after the storm broke two boards.
Bring a warm jacket on Saturday | since the boat leaves before sunrise.
He repaired the old radio himself | using parts from a broken lamp.
The recipe asks for lemon and honey | yet orange works just as well.
Please label every box clearly | before the movers come at noon.
Her flight was cancelled last night | which gave us one more dinner together.
The choir practises in the school hall | whenever the church is too cold.
""".strip().splitlines()


def script(rng, seconds, pause, rate, repeats=True):
    left = [] if repeats else rng.sample(SENTENCES + MORE, len(SENTENCES + MORE))
    words = 0
    spoken, plain = [], []
    while words < seconds * rate / 60 * (0.62 if pause and pause[0] >= 500 else 0.85):
        for clause in (rng.choice(SENTENCES) if repeats else left.pop()).split("|"):
            clause = clause.strip()
            plain.append(clause)
            spoken.append(clause + (f" [[slnc {rng.randint(*pause)}]]" if pause else ""))
            words += len(clause.split())
            if words >= seconds * rate / 60:
                break
    return " ".join(spoken), " ".join(plain)


def add_room(samples, rng, noise):
    """A room before and after the speech, and the speech's last 250 ms fading like a soft ending."""
    peak = max(1, max(abs(s) for s in samples))
    last = max(i for i, s in enumerate(samples) if abs(s) > peak * 0.02)
    out = array.array("h", samples[: last + 1])
    fade = 4000
    for i in range(max(0, len(out) - fade), len(out)):
        out[i] = int(out[i] * (1 - 0.7 * (i - (len(out) - fade)) / fade))
    out = array.array("h", [0] * 6400) + out + array.array("h", [0] * 6400)
    # A quiet room is never exact zeros. Half of the noise is slow, like a fan.
    level = 10 ** ((noise if noise is not None else -72) / 20) * 32768
    slow = 0.0
    for i in range(len(out)):
        slow = 0.97 * slow + 0.243 * rng.gauss(0, 1)
        out[i] = max(-32768, min(32767, int(round(out[i] + level * 0.707 * (slow + rng.gauss(0, 1))))))
    return out


def make(folder, voice, seconds, style, repeats):
    name, pause, rate, noise = style
    rng = random.Random(f"{voice}-{seconds}-{name}")
    spoken, plain = script(rng, seconds, pause, rate, repeats)
    base = os.path.join(folder, f"{seconds:03d}-{name}-{voice}")
    subprocess.run(["say", "-v", voice, "-r", str(rate), "-o", base + ".aiff", spoken], check=True)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", base + ".aiff", base + ".wav"], check=True)
    os.remove(base + ".aiff")
    with wave.open(base + ".wav") as source:
        samples = array.array("h", source.readframes(source.getnframes()))
    samples = add_room(samples, rng, noise)
    with wave.open(base + ".wav", "wb") as target:
        target.setnchannels(1)
        target.setsampwidth(2)
        target.setframerate(16000)
        target.writeframes(samples.tobytes())
    with open(base + ".txt", "w") as text:
        text.write(re.sub(r"\s+", " ", plain) + "\n")


def main():
    from concurrent.futures import ProcessPoolExecutor
    folder = sys.argv[1]
    os.makedirs(folder, exist_ok=True)
    repeats = "--no-repeats" not in sys.argv[2:]
    jobs = [(folder, v, s, t, repeats) for v in VOICES for s in SECONDS for t in STYLES]
    with ProcessPoolExecutor(4) as pool:
        for job in [pool.submit(make, *j) for j in jobs]:
            job.result()
    print(f"{len(jobs)} clips in {folder}")


if __name__ == "__main__":
    main()
