import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

type Exports = {
  memory: WebAssembly.Memory;
  allocate(capacity: number): number;
  render(length: number): number;
  output(): number;
};

const wasm = await readFile(new URL("markdown.wasm", import.meta.url));
const { instance } = await WebAssembly.instantiate(wasm);
const { memory, allocate, render, output } = instance.exports as Exports;

function html(markdown: string) {
  const source = new TextEncoder().encode(markdown);
  const input = allocate(source.length);
  new Uint8Array(memory.buffer, input, source.length).set(source);
  const length = render(source.length);
  return new TextDecoder("utf-8", { fatal: true }).decode(new Uint8Array(memory.buffer, output(), length));
}

const groups: Record<string, [markdown: string, html: string][]> = {
  "backslashes only escape punctuation": [
    ["C:\\Users \\d+ \\é", "<p>C:\\Users \\d+ \\é</p>"],
    ["\\# \\*a\\*", "<p># *a*</p>"],
    ["a\\\nb", "<p>a<br>b</p>"],
    ["a  \nb", "<p>a<br>b</p>"],
  ],
  "headings keep a marker that is part of the text": [
    ["# C#", '<h1 id="c">C#</h1>'],
    ["# a \\#", '<h1 id="a-">a #</h1>'],
    ["## a ##", '<h2 id="a">a</h2>'],
    ["   # a", '<h1 id="a">a</h1>'],
    ["    # a", "<p># a</p>"],
  ],
  "lines of only spaces are blank": [
    ["a\n \t\nb", "<p>a</p>\n<p>b</p>"],
    ["  \n", ""],
  ],
  "fences": [
    ["```\n```js\n```", "<pre><code>```js\n</code></pre>"],
    ["```\na\n`````\nb", "<pre><code>a\n</code></pre>\n<p>b</p>"],
    ["  ```\n  a\n    b\n c\n  ```", "<pre><code>a\n  b\nc\n</code></pre>"],
    ['```c++ title="a"\n<a>\n```', '<pre><code class="language-c++">&lt;a&gt;\n</code></pre>'],
    ['```"><b>\na\n```', '<pre><code class="language-&quot;&gt;&lt;b&gt;">a\n</code></pre>'],
  ],
  "links may be relative": [
    ["[a](b.html) [a](b/c?d=e:f) [a](?b)", '<p><a href="b.html">a</a> <a href="b/c?d=e:f">a</a> <a href="?b">a</a></p>'],
    ["a ![b](c.png)", '<p>a <span class="prose-inline-image"><img src="c.png" alt="b" loading="lazy"></span></p>'],
  ],
  "links may not name another scheme or host": [
    ["[a](javascript:b) [a](JAVA&#115;cript:b) [a](data:b) [a](tel:1)", "<p>a a a a</p>"],
    ["[a](//b) [a](/\\b) [a](\\\\b) [a](\\/b) [a](&#9;//b)", "<p>a a a a a</p>"],
    ["[a](java&colon;b) [a](\u200bjavascript:b) [a](some words)", "<p>a a a</p>"],
  ],
  "lists": [
    ["- a\n\n- b\n\n\n- c", "<ul><li>a</li><li>b</li><li>c</li></ul>"],
    ["1) a\n2) b\n3. c", '<ol><li>a</li><li>b</li></ol>\n<ol start="3"><li>c</li></ol>'],
    ["- a\n* b", "<ul><li>a</li></ul>\n<ul><li>b</li></ul>"],
    ["- a\n-\n- b", "<ul><li>a</li><li></li><li>b</li></ul>"],
    ["a\n2026. b", "<p>a\n2026. b</p>"],
    ["a\n1. b", "<p>a</p>\n<ol><li>b</li></ol>"],
    ["- a\n\nb", "<ul><li>a</li></ul>\n<p>b</p>"],
    ["- [x] a\n  b\n- [ ] - c", '<ul><li class="task"><input type="checkbox" checked disabled> a\n  b</li><li class="task"><input type="checkbox" disabled> - c</li></ul>'],
  ],
  "nested lists": [
    ["- a\n  b\n  - c\n- d", "<ul><li>a\n  b<ul><li>c</li></ul></li><li>d</li></ul>"],
    ["- a\n\t- b\n\t\t- c\n- d", "<ul><li>a<ul><li>b<ul><li>c</li></ul></li></ul></li><li>d</li></ul>"],
    ["1. a\n  - b\n2. c", "<ol><li>a<ul><li>b</li></ul></li><li>c</li></ol>"],
    ["- - a\n  - b", "<ul><li><ul><li>a</li><li>b</li></ul></li></ul>"],
  ],
  "items hold any block": [
    ["1. a\n\n   b\n\n2. c", "<ol><li>a<p>b</p></li><li>c</li></ol>"],
    ["- a\n  ```js\n  b\n    c\n  ```\n- d", '<ul><li>a<pre><code class="language-js">b\n  c\n</code></pre></li><li>d</li></ul>'],
    ["- ```\n  a\nb", "<ul><li><pre><code>a\n</code></pre></li></ul>\n<p>b</p>"],
    ["- a\n  > b\n  > c\n- d", "<ul><li>a<blockquote><p>b\nc</p></blockquote></li><li>d</li></ul>"],
    ["- # a\n- b\n  ---", '<ul><li><h1 id="a">a</h1></li><li><h2 id="b">b</h2></li></ul>'],
  ],
  "quotes": [
    ["> a\nb\n\nc", "<blockquote><p>a\nb</p></blockquote>\n<p>c</p>"],
    ["  > a\n > b", "<blockquote><p>a\nb</p></blockquote>"],
    ["> - a\nb", "<blockquote><ul><li>a\nb</li></ul></blockquote>"],
    ["> # a\nb", '<blockquote><h1 id="a">a</h1></blockquote>\n<p>b</p>'],
    ["> ```\n> a\nb", "<blockquote><pre><code>a\n</code></pre></blockquote>\n<p>b</p>"],
  ],
  "table rows may have any number of cells": [
    [
      "|a|b|\n|-|-|\n|1|\n|1|2|3|\n|\\d|\\||\n- c | d",
      '<div class="prose-table-wrap"><table><thead><tr><th>a</th><th>b</th></tr></thead><tbody><tr><td>1</td></tr><tr><td>1</td><td>2</td></tr><tr><td>\\d</td><td>|</td></tr></tbody></table></div>\n<ul><li>c | d</li></ul>',
    ],
  ],
  "definitions count outside quotes and lists": [
    ["[a] [b]\n\n- c\n\n  [b]: /b\n\n[a]: a.html", '<p><a href="a.html">a</a> [b]</p>\n<ul><li>c<p>[b]: /b</p></li></ul>'],
    ["- > c\n  > d\n\n[é]: /a 'é'\n\n[é]", '<ul><li><blockquote><p>c\nd</p></blockquote></li></ul>\n<p><a href="/a" title="é">é</a></p>'],
  ],
};

for (const [name, cases] of Object.entries(groups)) {
  void test(name, () => {
    for (const [markdown, expected] of cases) assert.equal(html(markdown), expected, markdown);
  });
}

void test("raw HTML is escaped", () => {
  assert.equal(html("- <b>\n\n  <i>"), "<ul><li>&lt;b&gt;<p>&lt;i&gt;</p></li></ul>");
});

void test("hostile nesting takes linear time", () => {
  const size = 200_000;
  const startedAt = performance.now();
  for (const unit of ["- ", "> ", "> - ", "1. ", "- a\n\n", "> a\nb\n", "- - - - - - a\n", "- ```\n", "  \n"]) {
    html(unit.repeat(size / unit.length));
  }
  html(Array.from({ length: 600 }, (_, depth) => `${"  ".repeat(depth)}- a`).join("\n"));
  html(`|${"a|".repeat(size / 4)}\n|${"-|".repeat(size / 4)}\n${"|\n".repeat(size / 4)}`);
  assert.ok(performance.now() - startedAt < 1_000);
});
