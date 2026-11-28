# EmbeddingGemma 2, LiteRT-LM (text only)

The optional search model for Ask on Android.

It is one file, `embeddinggemma-2-text-270m.litertlm` (164,626,432 bytes),
published as the GitHub Release `embeddinggemma-2-litertlm-v1` of this
repository and inside the app's Google Play asset pack. The app checks the file
against `MANIFEST.tsv` (size and SHA-256) before it loads it, wherever the file
came from. The file itself is not in the repository: it is larger than GitHub
allows in a commit.

## Where it comes from

This is Google's own Android build of
[`google/embeddinggemma-2`](https://huggingface.co/google/embeddinggemma-2),
taken from
[`litert-community/embeddinggemma-2-text-270m-litert-lm`](https://huggingface.co/litert-community/embeddinggemma-2-text-270m-litert-lm)
at revision `9be6e8b90982095dc05c2bd162e4b954ee4dbac7` (Apache-2.0). Nothing was
converted or changed here. The file's SHA-256,
`2d079ee2f6f066b1f368e8d7c819f55214eaef1d0513b312321901f30ab286fb`, is the one
Hugging Face records for it at that revision.

To check a copy:

```sh
curl -L -o embeddinggemma-2-text-270m.litertlm \
    https://huggingface.co/litert-community/embeddinggemma-2-text-270m-litert-lm/resolve/9be6e8b90982095dc05c2bd162e4b954ee4dbac7/embeddinggemma-2-text-270m.litertlm
shasum -a 256 -c Models/embeddinggemma-2-litertlm/SHA256SUMS.txt
```

## Why Android does not use the Apple model

Android cannot run Core ML. Google's file is already cut down in the way the
Apple conversion is: it holds the text encoder only, and the token-embedding
table sits outside the encoder. It differs in precision. Google stores both at
4 bits, from a model trained for that; the Apple conversion stores them at 8
bits. That is why this file is 165 MB and the Apple model 307 MB.

## Changing the model

A different file is a new release tag and a new entry here, never a new file
under an existing tag: every published build of the app holds the digest of
the file it was built for, and would reject anything else.

## Licence

Distributed under the Apache License, Version 2.0, with the notice in
[`NOTICE`](NOTICE). Google's model card adds that deployments must adhere to
the [Gemma Prohibited Use Policy](https://ai.google.dev/gemma/prohibited_use_policy).
