# Video editor: what the user wants, and what exists

Recorded on 28 December 2026. The user chose to extend this repository instead of starting a new project.

## In the user's words

> Essentially my workflow would be I record videos whether it's videos of the farm or videos of my software engineering content And then you would detect first of all which parts are not relevant due to moving camera So I want to be able to just cut for static images and then also cut for scenes So if there is a scene that repeats or where I correct myself that should also be detected And then I should be able to select the scenes that I want to include in the video And it should then put them together, apply LUT color grading I'm currently using the ARRI LUT color grading for all of my videos So it would be good to have that one which is available in DaVinci Otherwise I can also apply it manually afterwards And I also want to add subtitles of the spoken text in different languages or also subtitles as a comment in videos where I'm not talking but showing things

> And then for the engineering videos I want to display the diagrams that we were working on, on the diagram pages. These should be then shown in the video and it should be configured through prompting

## Settled

- The work goes into this repository, not into a new one.
- Only free tools. The user has the free edition of DaVinci Resolve. Controlling it from a terminal needs the paid edition; this tool renders without it.

## What exists and what is missing

| Wish | Today | Ticket |
|---|---|---|
| Cut out camera movement | built | 0014 tries it on real clips |
| Keep, remove and order scenes | built | none |
| Repeats and corrections | missing | 0010, 0011 |
| OBS recordings | missing | 0008, 0009 |
| Subtitles, translations, comments | built | none |
| ARRI look | missing for Blackmagic footage | 0015 |
| Diagrams in the video | missing | 0012, 0013 |

Tickets 0001 to 0007, 0016 and 0018 repair defects found on 28 December 2026 in a review and an end-to-end test of commit c76623b. Ticket 0017 closes a gap the test showed: two steps need the terminal.

## How the test was done

The test suite passed (1847 tests, 69 of them skipped). The end-to-end test used four generated clips. They were H.264 files named `.braw`, read by a stand-in for the BRAW decoder, with Arial instead of Inter. Real `.braw` files, translations and the ProRes master were not tested.

## Open decisions

- Screen and camera as two separate OBS files: whether the user records that way. No ticket exists for it yet.
- The questions in the section "Open decisions" of tickets 0005, 0009, 0010, 0012, 0013 and 0015.
