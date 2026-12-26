import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

// Run the page's actual non-builder methods with a mock ArkUI host under ordinary Node.
export function pageMethods(ts, file, names, globals) {
  const source = readFileSync(new URL('../entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8');
  const methods = names.map((name) => {
    const match = source.match(new RegExp('^  private (?:async )?' + name + '\\([\\s\\S]*?^  \\}', 'm'));
    assert.ok(match, 'Missing page method ' + name);
    return match[0];
  });
  const compiled = ts.transpileModule('class Page {\n' + methods.join('\n') + '\n}\nnew Page()', {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.None },
    reportDiagnostics: true
  });
  assert.equal(compiled.diagnostics.length, 0, 'Unable to compile ' + file);
  return runInNewContext(compiled.outputText, { ...globals });
}
