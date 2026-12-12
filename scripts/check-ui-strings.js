#!/usr/bin/env node
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.
//
// Brand / removed-feature guard for the built browser UI (S-100, RESULT.md
// "Network features"). Parses JavaScript/TypeScript files with the TypeScript
// compiler and reports every string literal, template text or JSX text that
// matches a forbidden pattern. Comments and identifiers are not checked: the
// licence headers say "Collabora Online contributors" and that stays, and an
// identifier such as `zoteroaddnote` is not shown to anyone.
//
// Usage: node check-ui-strings.js <path-to-typescript-module> <file>...
// Exit 1 if anything is found.
'use strict';
const fs = require('fs');
const ts = require(require('path').resolve(process.argv[2]));

// User-visible names that must not appear (case-sensitive, as written in UI text).
const FORBIDDEN = /\bCollabora\b|\bLibreOffice|\bZotero|\beID ?Easy|EIDEASY|\bOpenAI|\bMistral\b|\bGroq\b|\bTogether AI\b|\bAnthropic\b/;

let found = 0;
for (const file of process.argv.slice(3)) {
	const text = fs.readFileSync(file, 'utf8');
	const kind = /\.tsx$/.test(file) ? ts.ScriptKind.TSX : /\.ts$/.test(file) ? ts.ScriptKind.TS : ts.ScriptKind.JS;
	const sf = ts.createSourceFile(file, text, ts.ScriptTarget.ES2022, false, kind);
	const visit = (node) => {
		switch (node.kind) {
			case ts.SyntaxKind.StringLiteral:
			case ts.SyntaxKind.NoSubstitutionTemplateLiteral:
			case ts.SyntaxKind.TemplateHead:
			case ts.SyntaxKind.TemplateMiddle:
			case ts.SyntaxKind.TemplateTail:
			case ts.SyntaxKind.JsxText:
				if (FORBIDDEN.test(node.text)) {
					const { line } = sf.getLineAndCharacterOfPosition(node.getStart(sf));
					console.log(`${file}:${line + 1}: ${JSON.stringify(node.text).slice(0, 160)}`);
					found++;
				}
		}
		ts.forEachChild(node, visit);
	};
	visit(sf);
}
if (found) {
	console.log(`check-ui-strings: ${found} forbidden string(s)`);
	process.exit(1);
}
