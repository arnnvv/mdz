# markdown-zig

The Markdown renderer behind [arnnvv.com](https://www.arnnvv.com), written in Zig and compiled to WebAssembly with SIMD, bounds checks, and no host imports.

## Build

Requires Zig 0.17.1 and Bun 1.5.0, whose Unicode data the build uses for its character tables.

```sh
bun build.ts
shasum -a 256 markdown.wasm
```

Set `ZIG` to use a compiler that is not on the `PATH`, and pass a path to write the output elsewhere.

SHA-256: `8d8740868f17445408706fa0ad9b078ba86e78efa3e98035afc6a485333d1e0c`

The site vendors the result as `src/lib/markdown.wasm`, and its admin as `src/client/markdown.wasm`. Update both together. The site's `src/lib/render.test.ts` holds the tests.

## Dialect

Emphasis, code spans, links, and setext headings follow CommonMark, with the tables, task lists, strikethrough, and bare `http(s)` links of GitHub. It differs in these ways:

- Raw HTML is always escaped.
- Links may only be `http`, `https`, `mailto`, or relative. URLs are decoded once, then classified and written in that decoded form.
- Link definitions take one line and count only at the top level of the document.

## Interface

1. `allocate(capacity)` returns the address of an input buffer.
2. Write UTF-8 Markdown there, then call `render(length)`, which returns the length of the HTML.
3. Read that many bytes at `output()`. They stay valid until the next `allocate`.
