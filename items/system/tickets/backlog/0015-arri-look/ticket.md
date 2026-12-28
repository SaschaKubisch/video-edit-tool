# 0015 — The ARRI look for Blackmagic footage

Summary: The user compares the ARRI look with the current look on stills of their own footage and chooses one.
Parent: context/video-editor.md
Kind: feat

## Type

HITL — the choice of the look is the user's.

## What to build

The user grades with an ARRI LUT. That LUT expects ARRI LogC. The camera records Blackmagic Film Gen 5, so the picture has to be converted to LogC first; otherwise contrast and colours are wrong. Resolve's file `Arri Alexa LogC to Rec709.dat` is on the internal disk in `/Library/Application Support/Blackmagic Design/DaVinci Resolve/LUT/Arri/`, and the installed ffmpeg reads it. The tool accepts only `.cube` files.

After this ticket the conversion from Gen 5 Film to LogC and the ARRI LUT are combined into one `.cube` file, built from the formulas both makers publish. It can be chosen as the base look.

## Blocked by

- 0008-look-per-source — Each clip has its own base look (the ARRI look is a base look of camera clips)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write the conversion from the published formulas, with the sources, and test it against the values the makers give — proves: the conversion is right
3. Combine it with the ARRI LUT into one file and measure the error against the two separate steps — proves: combining loses nothing visible
4. Make stills of the user's footage: current look, ARRI look, ARRI LUT without conversion — proves: the user sees the difference
5. Record the choice in PRD.md — proves: the decision is written down
6. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_arri_look
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- Whether the terms of the ARRI file allow a copy in the repository. Build it from the installed file and keep it out of git.

HUMAN CHECK
- The stills, side by side.

## Open decisions

- PRD.md records the Blackmagic 'Gen 5 Film to Video' LUT as the base look and 'slay Film' as the creative LUT. The user now names the ARRI LUT: whether it replaces both or only one.
- Which ARRI LUT the user applies today.
