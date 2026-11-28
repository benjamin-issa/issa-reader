// Ask's optional search model, as a Google Play asset pack: the one pinned
// file (`Models/embeddinggemma-2-litertlm/MANIFEST.tsv`), which Play delivers
// on demand when a reader taps Download in Settings. It is not part of the
// install, and the app fetches the same file from this project's GitHub
// Release wherever Play cannot supply it.
//
// The file is not in the repository. `scripts/android-fetch-ask-model.sh
// --stage` puts it in `src/main/assets/`, and `scripts/android-release.sh`
// refuses a bundle whose pack does not hold it at its pinned size and
// SHA-256. With the folder empty, as in a fresh checkout, every other build
// and test runs as it always did, and a bundle's pack is simply empty.
plugins {
    alias(libs.plugins.android.asset.pack)
}

// A bundle cannot be built from a pack whose assets folder does not exist,
// and git keeps no empty folders: made here, so a fresh checkout bundles.
layout.projectDirectory.dir("src/main/assets").asFile.mkdirs()

assetPack {
    // Letters, digits and underscores only, and the name the app asks Play for.
    packName = "ask_search_model"
    dynamicDelivery {
        deliveryType = "on-demand"
    }
}
