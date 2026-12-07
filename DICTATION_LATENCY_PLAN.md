# Dictation latency

Updated December 7, 2026 · Lisan for macOS

## December 7 implementation and measurements

Settings → Dictation timing now shows the latest attempt, its longest measured stage, the median and p95 for observed editor updates, and timing coverage. Match the latest attempt to compare a similar editor, recording length, cleanup route, build, and first or warm decode. The last 500 attempts stay in local preferences. History contains durations, outcome categories, signal quality and any reported cleanup charges. It excludes transcript text, audio, key material, window titles and clipboard data.

The acoustic endpoint uses 10 ms microphone energy windows mapped onto the host clock. Keyboard events carry their original timestamp through the listener queue. An Accessibility observer is armed before paste and backed by bounded polling. The first matching editor value is a proxy for visibility. Reconnects, gaps in input timestamps, identical-text replacements and unreadable editor values can leave an interval unknown. Notes and dispatch-only pastes have separate endpoints. The existing clipboard lifetime and focus checks still apply.

### Local recognition

The final release-mode comparison used the same synthetic 16 kHz mono recording, capture accumulator and cached Parakeet v3 models. Each mode received its own real-time audio replay. The order alternated across pairs. Each row includes five warm trials per mode after an excluded first pair, with normal macOS access to Core ML. Times start at simulated shortcut release and end when the recognizer returns the final transcript.

| Audio | Default median | Experimental median | Default p95 | Experimental p95 |
| --- | ---: | ---: | ---: | ---: |
| 10.94 s | 239 ms | 247 ms | 246 ms | 252 ms |
| 32.83 s | 375 ms | 219 ms | 385 ms | 235 ms |

The experimental mode kept the short clip on batch recognition. It streamed the longer clip and reduced the median release-to-final recognition time by 42% (1.71×). Every word, including the final word, matched batch in these trials. Punctuation differed on the long fixture. Across the full capture and decode, median process CPU seconds were 0.36 vs. 0.37 for the short clip and 1.09 vs. 1.43 for the longer clip (default vs. experimental). The fixtures use the same list-formatting sentence, repeated three times for the longer one. Five warm trials do not establish general accuracy or a stable p95.

Streaming uses 10-second windows and starts at 15 seconds. Incomplete window coverage, dropped chunks, unsupported rates or microphone reconnects fall back to the sealed recording. Streaming was opt-in for this benchmark. It is now the default, and Lisan also displays live local drafts during speech. The benchmark predates the live preview. An initial sandboxed pilot used 5-second windows. An earlier native tuning run decoded the batch control immediately after streaming. The matched, independently paced figures above supersede both pilots.

### OpenRouter cleanup

The background trial sent 100 matched pairs to the app’s GPT-4.1 Mini model using the saved editing instructions and two synthetic transcripts. The order of the two routes alternated across pairs. Each row includes its first request. Times cover the completed edit, with the Keychain key loaded once for the benchmark. All 200 calls completed and retained the selected details. This simple content check does not score the entire edit.

| Provider selection | Requests | Median | p95 | Reported charge |
| --- | ---: | ---: | ---: | ---: |
| Current default | 100 | 1.037 s | 1.436 s | $0.03808 |
| Sort by latency | 100 | 1.169 s | 1.794 s | $0.03808 |

OpenRouter cleanup was the largest measured post-release component for these inputs, even with the shorter input spending 239 ms in median default recognition. The default provider routing stays in place. For local-only use, Settings → Post-processing offers basic cleanup. With experimental streaming and OpenRouter enabled, a second opt-in permits one provisional cloud edit during a pause. The completed dictation only reuses an exact byte match of both input and instructions. A mismatched result is discarded and a second request can incur a charge. The timing panel reports whether the input matched, remote wait time, local fallback time and available charges.

No live editor benchmark ran during these trials. Matched end-to-end medians, p95, insertion reliability, and the benefit of provisional cleanup still require normal-use samples. Actual rendering can precede or follow the first matching Accessibility value. A 10× end-to-end improvement has not been demonstrated.

### Reproduce the component trials

For recognition, use a 16 kHz mono CAF fixture of up to 40 seconds with the v3 models already cached. Set `LISAN_TIMING_FIXTURE` to the file path and run `swift test -c release --filter DictationTimingTests.testOfflineRecognitionBenchmark`. The runner defaults to five warm repetitions plus an initial trial at each length. It does not use a microphone, editor or remote cleanup.

To repeat the paid cleanup trial, compile `Sources/VoiceBar/OpenRouter.swift` and `scripts/benchmark-cleanup.swift` together with `xcrun swiftc -O -parse-as-library`, then run the executable with the desired pair count as its only argument. Each pair makes two paid requests. The runner prints timing, token counts, reported cost and content-check outcomes. It leaves the editor, clipboard, app preferences and Notes untouched.

## December 4 baseline

Lisan preloads Parakeet, but `DictationController.finish()` seals the recording before `SpeechService.transcribe` processes the entire utterance. Cleanup then runs before `TextInsertion.insert` sends Command–V. OpenRouter cleanup was enabled on the benchmark Mac. That path waits for a complete response, with a local fallback on failure. Its contribution to an actual dictation is still unmeasured.

| Audio duration | Median warm Parakeet time | Warm runs |
| --- | ---: | ---: |
| 2 s | 576 ms | 5 |
| 7.07 s | 610 ms | 7 |
| 10 s | 654 ms | 5 |
| 30 s | 1,796 ms | 5 |

The local benchmark linked the project's release FluidAudio 0.17.7 and VoiceBarCore objects, loaded the cached v3 models offline, decoded with fresh TDT state per run, and applied BasicCleanup. The input was a synthesized sentence, preconverted to mono 16 kHz, then cropped or repeated for the other lengths. The first decode in each group was excluded from the medians. For the seven-second clip the first decode after loading took 810 ms. BasicCleanup took under 0.1 ms at the median for every length. The process returned text, but Core ML emitted a sandbox warning for the encoder. Hardware acceleration equivalence with the installed app is unverified. These figures cover recognition only and establish no editor, microphone, cloud, or end-to-end timings.

The Settings timer starts inside the processing task, after capture stops. It ends after delivery, including clipboard restoration or note saving. In the paste path the first value check occurs after five 100 ms waits, and an unverifiable paste uses all ten waits. This introduces at least 500 ms into reported verified completion. Text can already be visible during that interval. The historical 2.98 s TextEdit measurement in DEVELOPMENT.md used a processing-and-insertion timer and an unknown utterance length.

## Analytics to add

Use one monotonic timeline per dictation, from the audio input clock through delivery. Keep a bounded local history of durations, route, build, and outcome. Exclude transcripts, audio, clipboard contents, field values, and window titles from analytics.

| Interval | Measurement |
| --- | --- |
| Last word → shortcut release | Estimate the end of the last voiced frame with a local voice activity detector. Map capture timestamps onto the same host clock as key-up. Record endpoint confidence and distinguish auto-stop, missing frames, and reconnects. Keep release-to-editor timing available when the speech endpoint is unknown. |
| Release → recognizer start | Timestamp the physical shortcut event, main-thread handler, and completion of capture sealing. This exposes queued work and capture teardown. |
| Recognition | Time sample conversion, decoder setup, and Parakeet inference separately. Capture audio duration, first decode since launch, and, for streaming trials, how much unprocessed audio remains at release. |
| Cleanup | Record the requested and actual route, start and finish of each attempt, remote time to first byte and response completion when available, and local fallback duration. Distinguish basic, Apple model, OpenRouter, timeout, and cancellation. |
| Delivery | Mark target validation, clipboard preparation, paste dispatch, first observed expected value, and clipboard restoration. For readable targets register an Accessibility observer before dispatch, then check the value promptly with bounded polling as a fallback. Keep the existing clipboard lifetime throughout the measurement phase. |
| User-visible endpoint | In production, use the first observed expected editor value as a labeled proxy. In a controlled editor benchmark, synchronize last voiced sample with the first rendered frame containing the final text. Calibrate the proxy with these runs. Record dispatch-only outcomes for opaque editors and measure Notes with a separate save metric. |

In Settings, show the last dictation's stage breakdown, then median, p95, sample count, verified coverage, and failure/fallback rates for recent attempts. Break down by cleanup route, audio length, editor family, and first versus warm decode. Rank stages by elapsed time within individual slow traces. Stage p95 values cannot be added to obtain end-to-end p95. Keep failures, cancellations, and note fallbacks visible beside the latency percentiles so a loss of successful insertions cannot masquerade as a speedup.

## Implementation order and decision gates

1. **Establish a comparable baseline.** Replay identical speech at real-time pace on the same Mac in release builds. Start with 10-second utterances in TextEdit and a Chromium editor, with OpenRouter enabled to match current usage. Include abrupt endings, pauses, and list-formatting instructions. Repeat with basic cleanup to isolate the remote cost. Collect at least 100 warm attempts per primary comparison for the median and p95, plus a separately reported first-decode cohort. Use fixed release offsets in replay and measure natural release offsets separately in everyday use.
2. **Move recognition into the time spent speaking.** Prototype the pinned FluidAudio `SlidingWindowAsrManager` with the cached v3 model. Feed bounded audio buffers off the microphone callback. Keep provisional words internal, process pauses opportunistically, and flush the remaining audio on release. Compare tail time for short phrases and longer dictations. The default window is long enough that short utterances may still pay for a full decode. Tune window and context sizes against accuracy, final-word loss, duplicate words, and CPU usage. Retain batch decoding for interrupted or incomplete streams.
3. **Choose the cleanup change from the measured budget.** If cloud cleanup dominates, benchmark the same editing instructions and utterances across faster provider/model routes. Include timeouts and formatting acceptance. If a whole-transcript request after release exceeds the target by itself, trial speculative cleanup during a natural pause with remote cleanup explicitly enabled. Reuse a result only when its input exactly matches the final transcript and instructions. Bound speculative requests and measure cost per dictation. A separate opt-in local fast mode can cover simple formatting. Report its speed independently of the cloud route.
4. **Tighten delivery where the measurements justify it.** Compare dispatch-to-editor time with dispatch-to-verification time. If only confirmation is slow, use early matching-value confirmation to update the bar. Keep clipboard restoration independent and honor intervening clipboard changes. Retain focus validation, single-paste delivery, and handling for opaque or delayed editors. Attribute improvements to the endpoint that actually moved.
5. **Verify the 10× claim.** For each matched cohort compute baseline median divided by candidate median, and baseline p95 divided by candidate p95. Require both ratios to reach 10 for the final-text endpoint before claiming a 10× improvement for that cohort. For example, a measured 2.5 s median would set a 250 ms median budget. Subtract measured release lag and editor rendering time to see what remains for recognition and cleanup. If release lag alone exceeds the budget, report the release-to-editor speedup separately. Preserve the project's 98% insertion-success target, compare transcript and formatting quality against the baseline, and verify focus changes, clipboard preservation, cancellation, and absence of duplicate inserts.
