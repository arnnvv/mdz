# mdz

Fast Markdown parser in Zig, compiled to WASM.

A 6 KB post takes about 3 µs on my Mac.

## Build

You need Zig 0.17.1 and Bun 1.5.0.

```sh
bun build.ts
bun test
```

## Use

```js
const { instance } = await WebAssembly.instantiateStreaming(fetch("markdown.wasm"));
const { memory, allocate, render, output } = instance.exports;

const markdown = new TextEncoder().encode("# hi");
const input = allocate(markdown.length);
new Uint8Array(memory.buffer, input, markdown.length).set(markdown);

const length = render(markdown.length);
const html = new TextDecoder().decode(new Uint8Array(memory.buffer, output(), length));
```

## What's different

- Raw HTML gets escaped, always.
- Links can only be `http`, `https`, `mailto` or relative.
- `[label]: url` has to fit on one line, and doesn't work inside quotes or lists.
- Indented code is just text. Use fences.
- The first text in a list item never gets a `<p>`, even with blank lines between items.
- Two spaces are enough to nest a list, even under `1.`.
