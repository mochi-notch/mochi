# Custom pets

Open Settings → Providers and use a provider's settings chevron to choose its mascot. Claude's selector is inside its account settings and applies to all Claude accounts. Antigravity/Gemini and Codex each have independent selectors. Choices apply to both the closed notch and expanded island, including sessions hosted in T3 Code.

Codex offers Terminal Buddy and Rocky. Claude offers its existing Clawd and Ember, an original warm sunburst companion. Antigravity/Gemini offers its existing alien, Orbit, and Spark, an original gradient star companion. Ember and Spark are Mochi artwork inspired by the providers' visual language, not additional official mascots. Existing mascot preferences carry over. Built-in choices stay specific to their provider; imported pets can be used with any provider.

Use **Import from Codex…** to preview compatible pets under `$CODEX_HOME/pets` (normally `~/.codex/pets`), then **Import & Use**. Use **Choose Folder…** for another location. The folder must contain `pet.json` and a PNG or WebP sprite sheet. Import creates an independent copy under `~/Library/Application Support/Mochi/Pets/`; Codex's files and selected pet are unchanged. Re-importing an identical pet selects its existing Mochi copy.

Supported formats:

| Version | Atlas | Grid |
| --- | --- | --- |
| 1 (also used when the version field is absent) | 1536 × 1872 | 8 × 9 |
| 2 | 1536 × 2288 | 8 × 11 |

The manifest fields are `id`, `displayName`, optional `description`, optional `spriteVersionNumber`, and `spritesheetPath`. Images must be smaller than 32 MB and stay within the pet folder; paths escaping via `..` or symbolic links are rejected. Unknown versions and mismatched dimensions produce an import error.

Mochi maps idle, working, waiting, waving, and compacting to Codex's idle, running, waiting, waving, and review animation rows. Sleeping holds the idle pose. Imported pets use their own animations without requiring Mochi's emotion variants, directional look tracking, or automatic mirroring. Their rendering includes an 18% inset for ear/head clearance and omits legacy sprite vertical offsets in the notch. Reduce Motion holds the first frame; display sleep and occlusion pause the animation.

Select an imported pet to reveal **Remove…**, or use its context menu. Removal moves only the Mochi copy to Trash, restores the previous built-in preference if needed, and never removes the original Codex package. Missing or invalid pets fall back to a built-in mascot.

## Verification

Run `bash scripts/test-custom-pets.sh /path/to/pet` for focused importer checks without Xcode. It uses a disposable library, checks the supplied pet read-only, generates v1 fixtures, rejects malformed paths/versions/dimensions, and tests recoverable removal of the temporary imported copy. `CodexPetLibraryTests` adds XCTest coverage with generated fixtures. Full app compilation and manual UI checks are still required for rendering, picker behavior, and Reduce Motion.
