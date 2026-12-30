import { execFileSync } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

/**
 * Compiles the Markdown renderer. Requires Zig 0.17.1, found through the ZIG environment variable
 * or the PATH. The first argument overrides the output path.
 */

const compiler = process.env["ZIG"] ?? "zig";
const outputPath = resolve(process.argv[2] ?? "markdown.wasm");

const categories = [/[\p{P}\p{S}]/u, /\p{L}/u, /\p{M}/u, /\p{N}/u, /[\p{C}\p{Z}]/u];
const dottedCapitalI = 0x130;

const properties: number[] = [];
const lowercase: { first: number; last: number; step: number; offset: number }[] = [];

for (let codePoint = 0; codePoint <= 0x10ffff; codePoint += 1) {
  const character = String.fromCodePoint(codePoint);
  const value =
    categories.findIndex((category) => category.test(character)) |
    (Number(/\p{Cased}/u.test(character)) << 3) |
    (Number(/\p{Case_Ignorable}/u.test(character)) << 4);
  if (value !== ((properties.at(-1) ?? -1) & 31)) {
    properties.push((codePoint << 5) | value);
  }

  const offset = (character.toLowerCase().codePointAt(0) ?? codePoint) - codePoint;
  if (offset === 0 || codePoint === dottedCapitalI) {
    continue;
  }
  const run = lowercase.at(-1);
  const step = run === undefined ? 0 : codePoint - run.last;
  if (run?.offset === offset && step <= 2 && (run.first === run.last || run.step === step)) {
    run.last = codePoint;
    run.step = step;
  } else {
    lowercase.push({ first: codePoint, last: codePoint, step: 1, offset });
  }
}

const tables = `pub const Run = struct { first: u21, last: u21, step: u21, offset: i32 };
pub const properties = [_]u32{ ${properties.join(", ")} };
pub const lowercase = [_]Run{ ${lowercase
  .map(
    ({ first, last, step, offset }) =>
      `.{ .first = ${first}, .last = ${last}, .step = ${step}, .offset = ${offset} }`,
  )
  .join(", ")} };
`;

const directory = await mkdtemp(join(tmpdir(), "markdown-"));
try {
  const tablesPath = join(directory, "tables.zig");
  await writeFile(tablesPath, tables);
  execFileSync(
    compiler,
    [
      "build-exe",
      "-target",
      "wasm32-freestanding",
      "-mcpu=generic+simd128+bulk_memory+sign_ext+nontrapping_fptoint",
      "-OReleaseSafe",
      "-fstrip",
      "-fno-entry",
      "--export=allocate",
      "--export=render",
      "--export=output",
      "--stack",
      "262144",
      "--dep",
      "tables",
      `-Mroot=${resolve("src/root.zig")}`,
      `-Mtables=${tablesPath}`,
      `-femit-bin=${outputPath}`,
    ],
    { cwd: directory, stdio: "inherit" },
  );
} finally {
  await rm(directory, { recursive: true });
}
