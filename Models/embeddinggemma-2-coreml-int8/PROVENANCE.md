# EmbeddingGemma 2, Core ML INT8 (text only)

The optional search model for Ask on iPhone, iPad and Mac.

Its nine files are published as the GitHub Release
`embeddinggemma-2-coreml-int8-v2` of this repository, and as an App Store asset
pack with the same ID. The app checks every file against `MANIFEST.tsv` (size
and SHA-256) before it loads anything, wherever the file came from. The files
themselves are not in the repository: two of them are larger than GitHub
allows in a commit.

## Where it comes from

- **Weights:** Google's
  [`google/embeddinggemma-2`](https://huggingface.co/google/embeddinggemma-2) at
  revision `f9972ac22e696a105c482202646979e33e4b5a1e` (Apache-2.0).
  `model.safetensors` there has SHA-256
  `197a32965d4b1105faf060417baa899e193fb73cd401f42ec9295234d5553d79`.
- **Conversion:** [`scripts/convert-embedding-model.py`](../../scripts/convert-embedding-model.py),
  written by xrishox. It builds the text tower from
  [`Delavalom/embeddinggemma-coreml`](https://github.com/Delavalom/embeddinggemma-coreml)
  at commit `a53192ec293ac9138cda9d0c84e7d8267bb60bf1` (Apache-2.0).
- **This build:** 28 November 2026, on an Apple M3 with macOS 27.2.1, Xcode 27.2
  (27B52), Python 3.12.12, torch 2.7.0, coremltools 9.0 and numpy 2.5.4.

## What was checked

The first release of this model, `embeddinggemma-2-coreml-int8-v1`, was built by
xrishox and published from his fork. This build was made from Google's weights
with his script and compared with his files:

- **Six of the nine files are byte-identical to his:** `weight.bin` (every
  weight of the model), `embeddings.int8`, `embeddings.int8.scale.f16`,
  `tokenizer.json`, `config.json` and `metadata.json`.
- **`model.mil` differs in one line,** the Core ML compiler's version
  (`3600.16.1` in his, `3605.1.1` here).
- **`coremldata.bin` and `analytics-coremldata.bin` differ** in the order of the
  model's four metadata strings and in a hash taken over them.
- **The outputs are bit-identical.** Both builds were run on the Neural Engine
  over 298 inputs (240 passages, 40 questions and 18 edge cases) and gave the
  same vectors, byte for byte.
- **Against Google's full-precision model** on the same inputs: mean cosine
  0.9998 (minimum 0.9994). For the 40 questions, the five nearest passages
  overlap by 98% on average and the nearest passage is the same for 38. The
  script's own check over 24 token sequences gives mean 0.999613 and minimum
  0.999250.

## Rebuilding it

On an Apple silicon Mac with Xcode's command-line tools and `uv`:

```sh
git clone https://github.com/Delavalom/embeddinggemma-coreml.git /tmp/egcm
git -C /tmp/egcm checkout a53192ec293ac9138cda9d0c84e7d8267bb60bf1
(cd /tmp/egcm && uv sync --group convert)
uv run --project /tmp/egcm --no-sync python scripts/convert-embedding-model.py \
    --egcm-dir /tmp/egcm \
    --out-dir /tmp/embeddinggemma-2-coreml-int8 \
    --release-dir /tmp/embeddinggemma-2-coreml-int8-release
shasum -a 256 -c Models/embeddinggemma-2-coreml-int8/SHA256SUMS.txt   # from the release directory
```

The script refuses to convert anything but the pinned Hugging Face files and the
pinned checkout. With the same Xcode, eight files come out with the digests in
`SHA256SUMS.txt`. `coremldata.bin` does not: the Core ML compiler writes its four
metadata strings in a different order on each run. With another Xcode,
`model.mil` also differs, in the compiler-version line.

## Changing the model

A different model is a new release tag and a new asset pack ID, never new files
under an existing one: every published build of the app holds the digests of
the files it was built for, and would reject anything else. Update
`MANIFEST.tsv` and `SHA256SUMS.txt` here together with `textManifest` in
`Packages/IssaAsk/Sources/IssaAsk/CoreMLEmbeddingModel.swift`. A test holds the
two to each other.

## Licence

The model is a modified version of Google's weights and is distributed under
the Apache License, Version 2.0, with the notice in [`NOTICE`](NOTICE). Google's
model card adds that deployments must adhere to the
[Gemma Prohibited Use Policy](https://ai.google.dev/gemma/prohibited_use_policy).
