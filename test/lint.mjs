#!/usr/bin/env node
// Structural lint for the GDScript of this repository, for checking without a Godot binary:
//   node test/lint.mjs
// Checks (each a hard error):
//   indent    every file indents with tabs only (no spaces, no mixed lines), blocks open with ':' and the next line
//             is exactly one level deeper, and every dedent lands on an enclosing level
//   brackets  (), [], {} and strings balance in every file
//   class     every class_name is unique, and SDK class_names are never used as identifiers in code (scripts use
//             preload constants, so a fresh clone runs without the editor's global class cache)
//   paths     every preload()/load()/extends "..." path, .tscn ext_resource, project.godot autoload/plugin path and
//             plugin.cfg script exists
//   secrets   no print/push_warning/push_error/log call prints a variable named like a token, secret, password or key
//   keywords  no identifier is a GDScript reserved word (namespace, trait, yield) or 4.3's "when"
//   variant   no ':=' infers from an obviously untyped value (await, .get(), a bare index, .data): Godot rejects it
//   casts     no 'as Array' / 'as Dictionary' casts of untyped values (typed vars instead)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const repo = process.env.SV_LINT_ROOT ? path.resolve(process.env.SV_LINT_ROOT) : path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const errors = [];
const err = (file, line, rule, msg) => errors.push(`${path.relative(repo, file)}:${line}: [${rule}] ${msg}`);

function walk(dir, out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (e.name === ".git" || e.name === ".godot" || e.name === "node_modules") continue;
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, out);
    else out.push(p);
  }
  return out;
}

const files = walk(repo);
const gdFiles = files.filter((f) => f.endsWith(".gd")).sort();

/** res:// or relative path -> absolute file path. */
function resolvePath(fromFile, p) {
  if (p.startsWith("res://")) return path.join(repo, p.slice("res://".length));
  if (p.startsWith("user://") || p.startsWith("uid://")) return null;
  return path.resolve(path.dirname(fromFile), p);
}

/**
 * Splits a GDScript source into per-line info: the code with strings blanked and comments removed, the bracket depth
 * at the line's start, and whether the line starts inside a multi-line string.
 */
function scan(file, text) {
  const lines = text.split("\n");
  const out = [];
  let depth = 0;
  let inTriple = null; // '"""' or "'''"
  const stack = [];
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i].replace(/\r$/, "");
    const startDepth = depth;
    const startInString = inTriple !== null;
    let code = "";
    let j = 0;
    while (j < raw.length) {
      if (inTriple) {
        const end = raw.indexOf(inTriple, j);
        if (end < 0) { j = raw.length; break; }
        j = end + 3;
        code += '""';
        inTriple = null;
        continue;
      }
      const ch = raw[j];
      if (ch === "#") break;
      if (raw.startsWith('"""', j) || raw.startsWith("'''", j)) {
        inTriple = raw.substr(j, 3);
        j += 3;
        continue;
      }
      if (ch === '"' || ch === "'") {
        let k = j + 1;
        let closed = false;
        while (k < raw.length) {
          if (raw[k] === "\\") { k += 2; continue; }
          if (raw[k] === ch) { closed = true; break; }
          k++;
        }
        if (!closed) err(file, i + 1, "brackets", "a string is not closed on its line");
        code += '""';
        j = k + 1;
        continue;
      }
      if ("([{".includes(ch)) { stack.push({ ch, line: i + 1 }); depth++; }
      if (")]}".includes(ch)) {
        const open = stack.pop();
        const want = { ")": "(", "]": "[", "}": "{" }[ch];
        if (!open) err(file, i + 1, "brackets", `'${ch}' closes nothing`);
        else if (open.ch !== want) err(file, i + 1, "brackets", `'${ch}' closes '${open.ch}' of line ${open.line}`);
        depth = Math.max(0, depth - 1);
      }
      code += ch;
      j++;
    }
    out.push({ n: i + 1, raw, code, startDepth, endDepth: depth, startInString });
  }
  if (inTriple) err(file, lines.length, "brackets", "a multi-line string is not closed");
  for (const open of stack) err(file, open.line, "brackets", `'${open.ch}' is never closed`);
  return out;
}

// ─── per-file checks ────────────────────────────────────────────────────────────────────────────────────────────

const classNames = new Map(); // name -> file
const scanned = new Map();

for (const file of gdFiles) {
  const text = fs.readFileSync(file, "utf8");
  const lines = scan(file, text);
  scanned.set(file, lines);

  // indent: tabs only
  let sawTab = false;
  let sawSpace = false;
  for (const l of lines) {
    if (l.startInString || l.startDepth > 0) continue;
    const lead = l.raw.match(/^[ \t]*/)[0];
    if (l.raw.trim() === "") continue;
    if (lead.includes(" ") && lead.includes("\t")) err(file, l.n, "indent", "tabs and spaces mixed in one indentation");
    if (lead.includes("\t")) sawTab = true;
    if (lead.includes(" ")) sawSpace = true;
  }
  if (sawTab && sawSpace) err(file, 1, "indent", "the file indents with both tabs and spaces");
  if (sawSpace) err(file, 1, "indent", "the file indents with spaces (this repository uses tabs)");

  // indent: block structure (logical lines only: not inside brackets or strings, not blank, not comment-only)
  const levels = [0];
  let expectDeeper = null; // line number of the opener
  for (const l of lines) {
    if (l.startInString || l.startDepth > 0) continue;
    if (l.code.trim() === "") continue;
    const level = (l.raw.match(/^\t*/)[0] || "").length;
    const top = levels[levels.length - 1];
    if (expectDeeper !== null) {
      if (level !== top + 1) err(file, l.n, "indent", `expected one level deeper than the block opened on line ${expectDeeper}`);
      levels.push(level);
      expectDeeper = null;
    } else if (level > top) {
      err(file, l.n, "indent", "indented deeper without a block opener (':') before it");
      levels.push(level);
    } else {
      while (levels.length > 1 && levels[levels.length - 1] > level) levels.pop();
      if (levels[levels.length - 1] !== level) err(file, l.n, "indent", "dedent to a level no block opened");
    }
    // The logical line ends where its brackets close: look at the last line of it.
    if (l.endDepth === 0 && /:\s*$/.test(l.code)) expectDeeper = l.n;
    if (l.endDepth > 0) {
      // A multi-line expression: find its last line to see whether it opens a block.
      const idx = lines.indexOf(l);
      for (let k = idx + 1; k < lines.length; k++) {
        if (lines[k].endDepth === 0) {
          if (/:\s*$/.test(lines[k].code)) expectDeeper = l.n;
          break;
        }
      }
    }
  }
  if (expectDeeper !== null) err(file, expectDeeper, "indent", "a block opener at the end of the file has no body");

  for (const l of lines) {
    const code = l.code;
    // class_name
    const cn = code.match(/^class_name\s+([A-Za-z_][A-Za-z0-9_]*)/);
    if (cn) {
      if (classNames.has(cn[1])) err(file, l.n, "class", `class_name ${cn[1]} is also declared in ${path.relative(repo, classNames.get(cn[1]))}`);
      else classNames.set(cn[1], file);
    }
    // reserved words as identifiers
    const decl = code.match(/\b(?:var|const|func|signal|class|enum)\s+([A-Za-z_][A-Za-z0-9_]*)/g) || [];
    for (const d of decl) {
      const name = d.split(/\s+/)[1];
      if (["namespace", "trait", "yield", "when"].includes(name)) err(file, l.n, "keywords", `'${name}' is a reserved word`);
    }
    const params = code.match(/^\s*(?:static\s+)?func\s+\w+\s*\(([^)]*)\)/);
    if (params) {
      for (const p of params[1].split(",")) {
        const name = p.trim().split(/[\s:=]/)[0];
        if (["namespace", "trait", "yield", "when"].includes(name)) err(file, l.n, "keywords", `parameter '${name}' is a reserved word`);
      }
    }
    // := from an untyped value
    const inf = code.match(/\bvar\s+\w+\s*:=\s*(.+)$/);
    if (inf) {
      const rhs = inf[1].trim();
      if (/^await\b/.test(rhs)) err(file, l.n, "variant", "':=' from await: give the variable a type");
      else if (/\.get\([^)]*\)\s*$/.test(rhs)) err(file, l.n, "variant", "':=' from Dictionary.get(): give the variable a type");
      else if (/^[A-Za-z_][\w.]*\[[^\]]*\]$/.test(rhs) && !/^parts\[/.test(rhs)) err(file, l.n, "variant", "':=' from an index: give the variable a type");
      else if (/\.data\s*$/.test(rhs)) err(file, l.n, "variant", "':=' from .data: give the variable a type");
    }
    // casts of untyped values
    if (/\bas\s+(Array|Dictionary)\b/.test(code)) err(file, l.n, "casts", "use a typed variable instead of 'as Array/Dictionary'");
  }
}

// ':=' whose value starts with a variable that has no static type (an untyped member, local, parameter or loop
// variable): Godot types such a variable as Variant and refuses the inference.
for (const file of gdFiles) {
  const lines = scanned.get(file);
  const members = new Set();
  let locals = new Set();
  for (const l of lines) {
    if (l.startInString || l.startDepth > 0) continue;
    const code = l.code;
    const indent = (l.raw.match(/^\t*/)[0] || "").length;
    const fn = code.match(/^\s*(?:static\s+)?func\s+\w+\s*\(([^)]*)\)/);
    if (fn && indent === 0) {
      locals = new Set();
      for (const p of fn[1].split(",")) {
        const name = p.trim().split(/[\s=]/)[0];
        if (name && !p.includes(":")) locals.add(name);
      }
      continue;
    }
    const untypedVar = code.match(/^\s*var\s+(\w+)\s*(=(?!=)|$)/);
    if (untypedVar) (indent === 0 ? members : locals).add(untypedVar[1]);
    const loop = code.match(/^\s*for\s+(\w+)\s+in\b/);
    if (loop) locals.add(loop[1]);
    const inf = code.match(/\bvar\s+\w+\s*:=\s*([A-Za-z_]\w*)/);
    if (inf && (locals.has(inf[1]) || members.has(inf[1]))) {
      err(file, l.n, "variant", `':=' from '${inf[1]}', which has no static type: give the variable a type`);
    }
  }
}

// class_name identifiers in code (outside their declaration). Comments and strings were removed by scan().
for (const file of gdFiles) {
  for (const l of scanned.get(file)) {
    if (/^class_name\b/.test(l.code)) continue;
    for (const name of classNames.keys()) {
      if (new RegExp(`\\b${name}\\b`).test(l.code)) {
        err(file, l.n, "class", `uses the class_name ${name}: preload the script into a constant instead`);
      }
    }
  }
}

// ─── paths ──────────────────────────────────────────────────────────────────────────────────────────────────────

function checkPath(file, line, p, what) {
  const abs = resolvePath(file, p);
  if (abs === null) return;
  if (!fs.existsSync(abs)) err(file, line, "paths", `${what} ${p} does not exist`);
}

for (const file of gdFiles) {
  const text = fs.readFileSync(file, "utf8").split("\n");
  text.forEach((raw, i) => {
    const code = raw.replace(/#.*$/, "");
    for (const m of code.matchAll(/\b(preload|load)\(\s*"([^"]+)"\s*\)/g)) checkPath(file, i + 1, m[2], m[1] + "()");
    const ext = code.match(/^extends\s+"([^"]+)"/);
    if (ext) checkPath(file, i + 1, ext[1], "extends");
  });
}
for (const file of files.filter((f) => f.endsWith(".tscn"))) {
  fs.readFileSync(file, "utf8").split("\n").forEach((line, i) => {
    const m = line.match(/^\[ext_resource[^\]]*\bpath="([^"]+)"/);
    if (m) checkPath(file, i + 1, m[1], "ext_resource");
  });
}
const projectFile = path.join(repo, "project.godot");
if (fs.existsSync(projectFile)) {
  fs.readFileSync(projectFile, "utf8").split("\n").forEach((line, i) => {
    for (const m of line.matchAll(/"\*?(res:\/\/[^"]+)"/g)) checkPath(projectFile, i + 1, m[1], "project path");
  });
}
for (const cfg of files.filter((f) => f.endsWith("plugin.cfg"))) {
  fs.readFileSync(cfg, "utf8").split("\n").forEach((line, i) => {
    const m = line.match(/^script="([^"]+)"/);
    if (m) checkPath(cfg, i + 1, m[1], "plugin script");
  });
}

// ─── secrets in output ──────────────────────────────────────────────────────────────────────────────────────────

const OUTPUT_CALL = /\b(print|prints|printt|printraw|print_rich|print_debug|printerr|push_warning|push_error|log_line|_log|_say)\s*\(/g;
const SECRET_NAME = /\b[A-Za-z_]*(token|secret|password|passwd|api_?key|apikey|nonce|ticket)[A-Za-z_0-9]*\b|\bkey\b|\bidempotency_key\b/i;
for (const file of gdFiles) {
  const lines = scanned.get(file);
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    for (const m of l.code.matchAll(OUTPUT_CALL)) {
      // The call's arguments: from the '(' to its matching ')', across lines if needed. Strings are already blanked.
      let text = "";
      let depth = 0;
      let started = false;
      outer: for (let k = i; k < lines.length; k++) {
        const code = k === i ? lines[k].code.slice(m.index + m[0].length - 1) : lines[k].code;
        for (const ch of code) {
          if (ch === "(") { depth++; started = true; if (depth === 1) continue; }
          if (ch === ")") { depth--; if (started && depth === 0) break outer; }
          text += ch;
        }
      }
      const hit = text.match(SECRET_NAME);
      if (hit) err(file, l.n, "secrets", `${m[1]}() is given '${hit[0]}': never print tokens, secrets or keys`);
    }
  }
}

// ─── results read without an ok check ────────────────────────────────────────────────────────────────────────────
// `x.data.size()`, `x.data[...]` or `x.data.get(...)` on a result that failed reads null: a SCRIPT ERROR that stops
// the function. Such a read must follow an ok check of the same variable (`if x.ok`, `if check_ok(x`, `x.ok and`,
// `if not x.ok: return`) on the same line or within the 12 lines before it, or go through data_size().

for (const file of gdFiles) {
  const lines = scanned.get(file);
  for (let i = 0; i < lines.length; i++) {
    for (const m of lines[i].code.matchAll(/\b(\w+)\.data(?:\.(?:size|get|has|keys|is_empty)\(|\[)/g)) {
      const v = m[1];
      if (v === "self") continue;
      const okHere = new RegExp(`\\b${v}\\.ok\\b|data_size\\(`).test(lines[i].code);
      let okBefore = false;
      for (let k = Math.max(0, i - 12); k < i && !okBefore; k++) {
        const c = lines[k].code;
        if (/^\s*(static\s+)?func\s/.test(c)) okBefore = false;
        if (new RegExp(`\\b(if|elif|and)\\b[^#]*(\\b${v}\\.ok\\b|check_ok\\(\\s*${v}\\b|data_size\\(\\s*${v}\\b)`).test(c)) okBefore = true;
      }
      if (!okHere && !okBefore) err(file, lines[i].n, "result", `${v}.data is read without checking ${v}.ok first (use data_size() or an ok check)`);
    }
  }
}

// ─── every test reaches its end marker ─────────────────────────────────────────────────────────────────────────

for (const file of gdFiles.filter((f) => /[\\/]test[\\/](unit|integration)[\\/]test_[^\\/]*\.gd$/.test(f))) {
  const lines = scanned.get(file);
  for (let i = 0; i < lines.length; i++) {
    if (!/^func test_/.test(lines[i].code)) continue;
    let last = null;
    for (let k = i + 1; k < lines.length; k++) {
      if (lines[k].code.trim() === "") continue;
      if (!lines[k].raw.startsWith("\t")) break;
      last = lines[k];
    }
    if (!last || last.code.trim() !== "done()" || last.raw.startsWith("\t\t")) {
      err(file, lines[i].n, "marker", "a test function must end with done() (the runner fails a test that does not reach it)");
    }
  }
}

// ─── engine API coverage ────────────────────────────────────────────────────────────────────────────────────────
// Every method or function the code calls that the repository does not define must be listed in API_CHECKLIST.md
// (checked there against the Godot 4.2 class reference).

const checklistFile = path.join(repo, "test", "API_CHECKLIST.md");
if (fs.existsSync(checklistFile)) {
  const checklist = fs.readFileSync(checklistFile, "utf8");
  const listed = new Set();
  for (const m of checklist.matchAll(/`([^`]+)`/g)) for (const w of m[1].matchAll(/[A-Za-z_]\w*/g)) listed.add(w[0]);
  const defined = new Set();
  for (const file of gdFiles) {
    for (const l of scanned.get(file)) {
      for (const m of l.code.matchAll(/\b(?:func|signal)\s+(\w+)/g)) defined.add(m[1]);
    }
  }
  const KEYWORDS = new Set(["if", "elif", "else", "while", "for", "match", "return", "and", "or", "not", "in", "await", "func", "super", "assert"]);
  for (const file of gdFiles) {
    for (const l of scanned.get(file)) {
      if (/^\s*(?:static\s+)?func\s/.test(l.code)) {
        // A declaration line: only calls in default values would count; skip it.
        continue;
      }
      for (const m of l.code.matchAll(/(\.)?\b([A-Za-z_]\w*)\s*\(/g)) {
        const name = m[2];
        if (KEYWORDS.has(name) || defined.has(name)) continue;
        if (/^[A-Z]/.test(name) && !m[1]) continue; // a constructor of a class constant (SVError.new is caught as .new)
        if (!listed.has(name)) err(file, l.n, "api", `${name}() is not in test/API_CHECKLIST.md (check it against the 4.2 reference)`);
      }
    }
  }
} else {
  err(checklistFile, 1, "api", "test/API_CHECKLIST.md is missing");
}

// ─── report ─────────────────────────────────────────────────────────────────────────────────────────────────────

const count = gdFiles.length;
if (errors.length > 0) {
  for (const e of errors) console.log(e);
  console.log(`\n${errors.length} problem(s) in ${count} GDScript files.`);
  process.exit(1);
}
console.log(`lint ok: ${count} GDScript files, ${classNames.size} class_names (${[...classNames.keys()].join(", ")})`);
