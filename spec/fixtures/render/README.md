# Writer rendering references

Run `bundle exec rake render:check` with MuPDF installed (`brew install mupdf`
or `apt install mupdf-tools`). The task draws each PDF at 72 dpi in RGB with
antialiasing and ICC transforms disabled. Each pixel may differ by at most
4 in Euclidean RGBA distance on the 0–255 scale. Page sizes must match.

The PDFs, actual PNGs and any diffs are in `tmp/render/`. CI uploads that
directory as `render-diffs` on failure. For an intentional change, inspect
the actual PNG against the source drawing and copy just the reviewed PNG
here. The check never updates the references.

## Example failure

Changing the fill in [outline.ps](../projection/ps/outline.ps) from
`0.5 0 1 setrgbcolor` to `1 0 0 setrgbcolor` made the task exit 1.
MuPDF 1.28.6 drew 1,631 changed pixels, highlighted in magenta. The
stroke and the other seven pages still matched.

| Reference | Diff |
| --- | --- |
| ![Purple fill with orange stroke](ps.png) | ![Changed fill highlighted in magenta](example/ps.diff.png) |
