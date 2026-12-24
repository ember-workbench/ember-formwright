---
'@ember-formwright/file-upload': patch
---

Fixes for the `file` and `files` controls:

- `file`: a new choice replaces an upload that still runs or that failed. Before, a slow first
  upload replaced the file that the user chose last.
- A failed upload shows "Upload failed" when the error has no message. Before, a `Response` from
  `file.upload()` showed as "[object Response]".
- A disabled or readonly field hides the Retry and remove buttons of a failed upload.
- `accepts` takes each file for `*` and `*/*`.
- `formatSize` shows "1 MB", not "1,000 kB", for a size that rounds up to the next unit.
