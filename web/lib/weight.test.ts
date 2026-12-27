import assert from "node:assert/strict";
import { statSync } from "node:fs";
import { test } from "node:test";
import { imageConfigDefault } from "next/dist/shared/lib/image-config.js";
import config from "../next.config.ts";

test("the font and the icon, which every first visit loads, stay small", () => {
  const bytes = (file: string) => statSync(new URL(`../app/${file}`, import.meta.url)).size;
  assert.ok(bytes("fonts/instrument-sans.woff2") < 32_000, "take the width axis out: fonttools varLib.instancer <font> wdth=drop");
  assert.ok(bytes("icon.png") < 10_000, "save it with a palette: sharp's png({ palette: true, effort: 10, compressionLevel: 9 })");
});

test("Home comes at 2,400 pixels where a sharp laptop needs 2,242, and none of Next's own sizes is missing", () => {
  const sizes = config.images?.deviceSizes ?? [];
  assert.equal(sizes.find(size => size >= 2242), 2400);
  assert.deepEqual(imageConfigDefault.deviceSizes.filter(size => !sizes.includes(size)), []);
});
