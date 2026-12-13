# Release descriptions

One file per release tag. The first line is the release title, the text
after the blank line is its description. `scripts/release-publish.sh`
fills in:

- `@COMMIT@` / `@SHORT@` – the commit the images were built from (full / 7 characters)
- `@NOTE@` – the note given when publishing (" – <note>"), or nothing
- `@FILE@` – the name of the release's first file (the APK of wifimgr-latest)

The files are copied into the build artifact, so a later publish of a
tested run uses the descriptions of the commit that was built.
