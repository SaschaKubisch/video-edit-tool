# 0013 — Diagrams from the diagram pages, placed by prompt

Summary: The user says which diagram step to show at which words, and the film shows it there.
Parent: context/video-editor.md
Kind: feat

## Type

AFK

## What to build

The agentic-engineering repository has one diagram page per episode, `content/youtube/episodes/ep<N>-<slug>/diagram-page.html`, with numbered steps. The README in the folder `diagram-page/` beside it has a table that lists, for each step, what appears and what the presenter says.

After this ticket `main.py diagrams import <episode folder>` makes one image per step and an index with the spoken sentences. `main.py diagrams propose` compares these sentences with the transcript and suggests a place for each step. The user corrects it in words, for example: 'show the harness picture when I explain the worker'. The diagram pages are only read.

## Blocked by

- 0012-picture-layer — Show an image or a clip over the film (needs inserts to show an image)
- 0009-screen-recordings — A film from one OBS recording (engineering videos are OBS recordings)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Open the page in a headless browser and save every step as an image at the size of the film; read the step table — proves: every step has its picture and its words
3. Suggest places from transcript and spoken sentences, with a certainty — proves: steps come in order at the right words
4. Place, move and remove steps by number and by quoted words, with a dry run — proves: a request in words becomes inserts
5. Describe the way of working in CLAUDE.md, as for scene requests — proves: a new session can do it
6. End to end: a generated recording with spoken sentences and a small test page; check the picture at known times — proves: the right step is on screen
7. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_diagram_steps
.venv/bin/python -m unittest tests.test_diagram_places
.venv/bin/python -m unittest tests.test_claude_md
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- A real episode: ticket 0014.

HUMAN CHECK
- One episode section with its diagrams: does each picture come at the right word?

## Open decisions

- Whether a step fades in or appears at once. The diagram page itself moves within 500 to 800 ms.
