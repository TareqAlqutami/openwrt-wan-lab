# payload/

Anything you put here (or any directory you point `PAYLOAD_DIR` at) appears **read-only at
`/payload`** in the router container. See `docs/EXTENDING.md`. The repository-root `.gitignore` excludes payload
contents from Git by default; deliberately force-add files only if they are intended to be public.
