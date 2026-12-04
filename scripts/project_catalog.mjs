import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { projectTemplates } from "../src/panel/catalog-data.mjs";

const { templates, translations } = JSON.parse(readFileSync(0, "utf8"));
const { cards, identities } = projectTemplates(templates, translations);
const tags = new Set(cards.flatMap(card => [...card.tags, ...card.hidden, ...Object.keys(card.enchantments)]));
const labelKeys = Object.fromEntries([...tags].sort().map(tag => [
  tag, createHash("md5").update(tag).digest("hex"),
]));
const labels = Object.fromEntries(Object.entries(labelKeys)
  .map(([tag, key]) => [tag, translations[key]])
  .filter(([, value]) => value && !value.includes("<")));
process.stdout.write(JSON.stringify({ cards, identities, labels, labelKeys }));
