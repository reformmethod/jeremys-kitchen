// node build.mjs -> public/. No packages needed.
import { readFileSync as r, writeFileSync as w } from 'node:fs';
import { createHash } from 'node:crypto';
let h = r('src/app.html', 'utf8'); const i = h.lastIndexOf('<script>'), j = h.lastIndexOf('</script>');
const app = h.slice(i + 8, j), data = JSON.stringify(JSON.parse(r('src/data.json', 'utf8'))).replace(/</g, '\\u003c');
h = (h.slice(0, i) + '<script src="/config.js"></script><script src="/backend.js"></script><script src="/app.js"></script>' + h.slice(j + 9)).replace('__LOGO__', '/logo.png').replace('__DATA__', () => data);
const back = r('src/backend.js', 'utf8'), conf = r('src/config.js', 'utf8'), v = createHash('sha256').update(h + app + back + conf).digest('hex').slice(0, 12);
w('public/index.html', h); w('public/app.js', app); w('public/backend.js', back); w('public/config.js', conf); w('public/sw.js', r('src/sw.js', 'utf8').replace('__VERSION__', v));
console.log('built', v);
