---
name: lightkeeper
description: "Lightkeeper's five procedures for the knowledge vault, the map of a codebase: init (create or connect a vault for a repo), seed (propose its first notes), tidy (work the notes that need attention), trace (write up one flow), release (record a release). Use when the user types /lightkeeper <procedure> or asks to set up, seed or tidy a codebase map."
---

# Lightkeeper procedures

The first word of the request picks the procedure: `init`, `seed`, `tidy`, `trace` or `release`. With no word, name the five in one line each and ask which.

Print the procedure and follow it:

```bash
cat "{baseDir}/../../commands/<procedure>.md"
```

`{baseDir}` is the folder this file is in. In the procedure:

- `${CLAUDE_PLUGIN_ROOT}` is the plugin's folder. Get its path with `cd -P "{baseDir}/../.." && pwd`; the `-P` matters, because this folder is a link.
- `$ARGUMENTS` is the rest of the request, after the procedure's name.
- `/lightkeeper:seed` and the like mean this skill with that word: tell the user `/lightkeeper seed`.

Run every command from inside the checkout the user means. Your workspace is often not the code repo, and `init` with no arguments covers the repo it is run in. If it isn't clear which checkout that is, ask.
