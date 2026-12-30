# Roadmap

[← Back to the overview](../README.md)

## Next

- [ ] Test with an unmodified App Store copy of Logic Pro 13.0: installation, start, signature check
- [ ] Measure installation times for a disk image and for a folder
- [x] Run on a second computer with another graphics card (first test report, December 2026)
- [x] Work on whole songs from start to end without a restart (automatic test, 26 songs in a row)

## Known gaps

- [ ] Memory still grows by about 85 MB per song
- [ ] Hours of recording from a real audio interface are not tested
- [ ] Neural characters of the Mastering Assistant
- [ ] MIDI keyboards and controllers are tested with simulated devices only
- [ ] Dragging regions from Logic to Explorer
- [ ] Names of sound packs are English at the very first start
- [ ] *Go to Position* shows a default time that differs from a Mac

## Speed

- [ ] Edge of the library: from about 18 ms to under 16.7 ms per picture. This needs drawing in a thread of its own.
- [ ] Instrument windows: from 0.35 to 0.6 s to 0.1 s

## For developers

- [ ] A build that works from a fresh clone
- [ ] Automatic checks for the parts that do not need Logic Pro
- [ ] Notes for each framework: what is there and what is missing

## Ideas, not decided

- An updater for LogicBridge
- Support for later versions of Logic Pro

## Not planned

- Anything that removes or skips copy protection
- Support for altered copies of Logic Pro
- Shipping files of Apple
