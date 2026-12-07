# Local text cleanup for Lisan

## What to try first

Benchmark Gemma 4 E2B Instruct (4-bit) and Qwen2.5-1.5B Instruct (4-bit) with the same saved transcripts and cleanup instructions. Gemma is the first candidate because it was nearly as fast on a short English dictation and had fewer word errors across the published fixtures. Qwen is promising for longer text. Both still need to demonstrate that they preserve names, numbers and negations while choosing paragraphs, bullets and numbered steps appropriately.

## Published cleanup timings

| Model | Hardware | Short dictation | Longer dictation | Quality and limits |
| --- | --- | --- | --- | --- |
| Qwen2.5-1.5B Instruct, 4-bit | M1 Pro, 16 GB | 210 ms | 1.61 s | 10% mean word error rate across six fixtures |
| Gemma 4 E2B Instruct, 4-bit | M1 Pro, 16 GB | 240 ms | 3.19 s | 2% mean word error rate across the same fixtures |
| Vedu Scribe 0.8B | M4 Pro | About 100 ms median, 400 ms p95 per dictation | No comparable long-input result | English dictation specialist, 535 MB on disk. The author requires a fixed system prompt and supports a limited set of formatting controls. |

Saydrop measured three timed runs after warmup for each fixture. The short English sample contained 34 words and the long German sample contained 230. Their word error metric ignores case and punctuation. Vedu's figures come from its author on a newer chip. These figures measure cleanup alone. [Saydrop benchmark and methodology](https://saydrop.squibble.ch/blog/benchmarking-local-ai-dictation-models) · [Vedu Scribe model card](https://huggingface.co/heyvedu/vedu-scribe-0.8b)

## Measurements on Sanju's M1 Pro

On December 7, 2026, a local harness exercised Apple's built-in model with Lisan's cleanup prompt, synthetic transcripts and instructions for lowercase, prose, genuine unordered lists and ordered steps. The first prose response took 3.64 s. A fresh session prewarmed for 1.5 s took 1.33 s from request to complete output for the same passage. Both preserved the decimal, negation and requested lowercase. The picnic-packing list took 1.36 s in a fresh session and 1.31 s in a prewarmed session. Both returned it as a paragraph. The model refused a benign ordered-steps fixture and the harness stopped. These few samples cannot establish a latency distribution.

For context, OpenRouter cleanup took 1.45 s on a recent real hold. The recordings and prompts in the published runs differ. To estimate the gain for Lisan, compare the same transcripts across backends and record both cleanup duration and release-to-paste time. Include first use, warm runs, short commands and longer dictations. Score whether ordinary paragraphs stay paragraphs, and whether genuine lists are formatted correctly.

## Why prompt length matters

One separate community run of 8-bit Qwen3-0.6B on a 14-GPU-core M1 Pro with 32 GB reported 1,371 input tokens/s and 138.5 generated tokens/s at a 1,024-token context. With uncached input, a rough estimate for 820 prompt tokens and 30–60 output tokens is **0.82–1.03 s** (820/1,371 plus 30–60/138.5), before loading or app overhead. At 128 input tokens, the same arithmetic gives **0.31–0.53 s**. Different tokenizers count the same text differently. These projections illustrate the value of a short or cached instruction prefix and apply only to this model and runtime. Saydrop found the 0.6B model sometimes left fillers and casing errors. [M1 Pro throughput measurement](https://omlx.ai/benchmarks/performance/ankh1v0v) · [Saydrop quality results](https://saydrop.squibble.ch/blog/benchmarking-local-ai-dictation-models)

Lisan currently creates a fresh Apple language-model session at cleanup time using its separate on-device editing instructions. A future local trial can prepare that session at shortcut press and reuse the static instruction prefix within the same hold. Apple recommends at least one second of lead time and explains that system load can affect prewarming. The first measured response above includes first-use effects; model residency before the trial was unknown. [Apple session-prewarming documentation](https://developer.apple.com/documentation/foundationmodels/languagemodelsession/prewarm(promptprefix:))
