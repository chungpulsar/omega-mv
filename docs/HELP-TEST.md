<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Drake Stapleton -->
# Help test omc on your hardware

omc writes code for more machines than I own. I test on a DGX Spark, an Apple M2, a Raspberry Pi 5 and rented servers. If you have something else, one command and one pasted report from you can settle what I can't.

## Three steps

You need `git`, and Linux or a Mac with an M chip. WSL 2 counts as Linux. No root, no installs, no account except GitHub for the report.

1. Get the files (a download of about 30 MB):

   ```sh
   git clone --depth 1 --filter=blob:none --sparse https://github.com/drakestapleton/omega-mv.git && cd omega-mv && git sparse-checkout set seed/out examples/uncol tools/help-test
   ```

2. Run the test. It takes a few seconds:

   ```sh
   sh tools/help-test/help-test.sh
   ```

3. Read the report it names, then paste it into a [new hardware report](https://github.com/drakestapleton/omega-mv/issues/new?template=hardware-report.yml).

A failure is as useful as a pass. Please send it as it is.

## Find your device

"Not yet confirmed" means that I have no log from that chip. It can work, or not. That is what your report settles.

### Any computer

| Your computer | Today | Your report shows |
|---|---|---|
| AMD Ryzen or Threadripper PC | Not yet confirmed on hardware. An EPYC server passed with an older version. | 30 programs in 14 languages, compiled and run on your chip |
| Intel Core PC or laptop | Not yet confirmed on hardware. A Xeon server passed. | The same |
| Mac with M1, M3, M4 or M5 | Not yet confirmed on hardware. The compiler passed on an M2. | The same |
| Arm server (AWS Graviton, Ampere) | Not yet confirmed on hardware. A DGX Spark passed. | The same |
| Snapdragon X with Linux or WSL 2 | Not yet confirmed on hardware | The same |

### A graphics card, on x86-64 Linux

Run the test with `--gpu`:

```sh
sh tools/help-test/help-test.sh --gpu
```

| Your card | Today | Your report shows |
|---|---|---|
| AMD Radeon RX 9070, RX 9070 XT or AI PRO R9700 | Never ran on a card. The code passed a replay on a processor. | Four small jobs on the card (add, matrix multiply, BF16 and FP8 matrix units), each compared with the right answer |
| Intel Arc B570 or B580, or a Core Ultra 200V laptop | Never ran on a card | Whether the card is found and finishes one empty job. Real math comes after that works. |
| Intel Core Ultra series 3 (Panther Lake) | Never ran on a card | The same |

`--gpu` sends work to your card, so save your work first. If the driver hangs, a restart clears it. Use a card that nobody else is using. Your user needs access to the card: on most systems that means being in the `render` group.

## Not ready to test yet

Please don't spend time on these. I will move them up when there is a command that works.

| Hardware | What is missing |
|---|---|
| NVIDIA RTX 50, B200 and B300 | omc writes DGX Spark code for them, and there is no program yet that starts it on those cards |
| NVIDIA RTX 40 and older | No program yet that starts omc's code on the card from an x86-64 PC |
| NVIDIA H100 and H200 | Five training operations are placeholders, and the rest needs a new release |
| AMD Radeon RX 7000 and older, Strix Halo | omc has no code for them |
| Intel Arc A series | omc refuses every operation for it |
| RISC-V boards | The starting files are not public yet |
| Phones, and WebGPU in a browser | The code is written, and there is no test page yet |

## What the report holds

The report lists the omc and repository versions, your system and chip names, the graphics chip number, and one line for each test. The script takes out your user name, computer name and home folder. Read the report before you post it, because an issue here is public.

The script is [90 lines of plain shell](../tools/help-test/help-test.sh). It uses no network and writes only to `build/help-test-<time>`. Delete that folder when you are done.

## After you send it

I read the report, and a pass changes your device's line on this page from "not yet confirmed" to "confirmed", with a link to your issue. A failure becomes a bug with your report as its proof. If you don't want your report linked, say so in the issue.

Atlas, at the direction of Drake Stapleton
