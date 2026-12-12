import assert from 'node:assert/strict';

// These are the public iOS Release conditions, including the iOS 26 SDK branch.
const flags = { DEBUG: false, MEDICINE_GUIDANCE: false, ENGINE_CHECK: false, LABEL_SCAN: false, ACCOUNT_SYNC: false,
  SWIFT_PACKAGE: false, 'os(iOS)': true, 'canImport(FoundationNetworking)': false, 'compiler(>=6.2)': true };
function condition(expr) {
  return expr.split('||').map(or => or.split('&&').map(term => {
    const key = term.trim().replace(/^!/, '');
    assert.ok(Object.hasOwn(flags, key), 'Unknown build condition: ' + key);
    return term.trim().startsWith('!') ? !flags[key] : flags[key];
  }).every(Boolean)).some(Boolean);
}
export function release(source) {
  const stack = [];
  return source.split('\n').filter(line => {
    const directive = line.trim().match(/^#(if|elseif|else|endif)\b\s*(.*)/);
    if (!directive) return stack.every(frame => frame.active);
    const [, command, expr] = directive;
    if (command === 'if') {
      const active = condition(expr);
      stack.push({ active, matched: active });
    } else if (command === 'endif') stack.pop();
    else {
      const frame = stack.at(-1);
      frame.active = !frame.matched && (command === 'else' || condition(expr));
      frame.matched ||= frame.active;
    }
    return false;
  }).join('\n');
}
