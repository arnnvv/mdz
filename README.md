# markdown-zig

The Markdown renderer behind [arnnvv.com](https://www.arnnvv.com), written in Zig and compiled to WebAssembly with SIMD, bounds checks, and no host imports.

## Build

Requires Zig 0.17.1 and Bun 1.5.0, whose Unicode data the build uses for its character tables.

```sh
bun build.ts
shasum -a 256 markdown.wasm
```

SHA-256: `def73dd4cc4574656052537c0e3bb7ce6eeb26ebb1791b23d3f78392c8028da2`

The site vendors the result as `src/lib/markdown.wasm`. Its `src/lib/render.test.ts` holds the tests.

## Interface

1. `allocate(capacity)` returns the address of an input buffer.
2. Write UTF-8 Markdown there, then call `render(length)`, which returns the length of the HTML.
3. Read that many bytes at `output()`. They stay valid until the next `allocate`.
